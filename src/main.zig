//! STM32 firmware entry point in Zig, on top of the CubeMX HAL C project.
//! CubeMX still owns clocks, GPIO and peripheral init; Zig calls the HAL
//! functions through bindings imported from the generated C headers.

const std = @import("std");
const spec = @import("app_spec.zig");
const features = @import("cubemx_features");
const logic = @import("logic.zig");
const c = @import("hal.zig").c;

const i2c_slave_addr: u16 = 0x50 << 1;
const i2c_mem_addr: u16 = 0x00;
const pwm_compare: u32 = spec.expected_pwm_compare;
const io_timeout_ms: u32 = 100;
const adc_poll_timeout_ms: u32 = 10;
const timer_events_wanted: u32 = spec.timer_events_min;
const timer_wait_ms: u32 = 500;

const result_len = spec.result_fields.len;
const idx = struct {
    const magic = spec.fieldIndex("magic");
    const done = spec.fieldIndex("done");
    const i2c_status = spec.fieldIndex("i2c_status");
    const spi_status = spec.fieldIndex("spi_status");
    const spi_rx = spec.fieldIndex("spi_rx");
    const uart_status = spec.fieldIndex("uart_status");
    const uart_len = spec.fieldIndex("uart_len");
    const pwm_status = spec.fieldIndex("pwm_status");
    const pwm_compare = spec.fieldIndex("pwm_compare");
    const adc_status = spec.fieldIndex("adc_status");
    const adc_value = spec.fieldIndex("adc_value");
    const timer_start_status = spec.fieldIndex("timer_start_status");
    const timer_irq_count = spec.fieldIndex("timer_irq_count");
    const timer_callback_count = spec.fieldIndex("timer_callback_count");
    const zig_simd_check = spec.fieldIndex("zig_simd_check");
    const tick_end = spec.fieldIndex("tick_end");
};

/// Results read back over SWD by scripts/verify.sh. Field names and order live
/// in src/app_spec.zig so the verifier metadata is generated from the same data.
export var zig_results: [result_len]u32 = blk: {
    var values: [result_len]u32 = @splat(0);
    values[idx.magic] = spec.magic;
    values[idx.done] = 0;
    values[idx.i2c_status] = spec.sentinel_base | 1;
    values[idx.spi_status] = spec.sentinel_base | 2;
    values[idx.uart_status] = spec.sentinel_base | 3;
    values[idx.pwm_status] = spec.sentinel_base | 4;
    values[idx.adc_status] = spec.sentinel_base | 5;
    values[idx.timer_start_status] = spec.sentinel_base | 6;
    break :blk values;
};

fn resultPtr() *volatile [result_len]u32 {
    return &zig_results;
}

/// Raw TIM3 interrupt vector. CubeMX did not generate this handler because
/// TIM3 NVIC was disabled in .ioc, so Zig provides the strong symbol and
/// forwards to the HAL IRQ handler, which calls our Zig callback.
export fn TIM3_IRQHandler() callconv(.c) void {
    if (comptime features.has_tim3) {
        const r = resultPtr();
        r[idx.timer_irq_count] +%= 1;
        c.HAL_TIM_IRQHandler(&c.htim3);
    }
}

/// HAL callback invoked by HAL_TIM_IRQHandler on update events.
export fn HAL_TIM_PeriodElapsedCallback(htim: *c.TIM_HandleTypeDef) callconv(.c) void {
    _ = htim;
    if (comptime features.has_tim3) {
        const r = resultPtr();
        r[idx.timer_callback_count] +%= 1;
    }
}

export fn main() callconv(.c) noreturn {
    const r = resultPtr();

    c.cubemx_bridge_init();

    r[idx.zig_simd_check] = logic.computeCheck();

    if (comptime features.has_i2c1) {
        var payload = [_]u8{ 0x12, 0x34 };
        // No slave attached: HAL returns an error after bus timeout, which
        // still proves the I2C peripheral/HAL path executed.
        r[idx.i2c_status] = @intCast(c.HAL_I2C_Mem_Write(
            &c.hi2c1,
            i2c_slave_addr,
            i2c_mem_addr,
            c.I2C_MEMADD_SIZE_8BIT,
            &payload,
            payload.len,
            io_timeout_ms,
        ));
    } else {
        r[idx.i2c_status] = spec.skipped;
    }

    if (comptime features.has_spi1) {
        const tx = [_]u8{ 0xA5, 0x5A };
        var rx = [_]u8{ 0, 0 };
        r[idx.spi_status] = @intCast(c.HAL_SPI_TransmitReceive(&c.hspi1, &tx, &rx, tx.len, io_timeout_ms));
        r[idx.spi_rx] = (@as(u32, rx[0]) << 8) | rx[1];
    } else {
        r[idx.spi_status] = spec.skipped;
    }

    if (comptime features.has_usart1) {
        const msg = "zig-uart\n";
        r[idx.uart_len] = msg.len;
        r[idx.uart_status] = @intCast(c.HAL_UART_Transmit(&c.huart1, msg.ptr, msg.len, io_timeout_ms));
    } else {
        r[idx.uart_status] = spec.skipped;
    }

    if (comptime features.has_tim1) {
        r[idx.pwm_status] = @intCast(c.HAL_TIM_PWM_Start(&c.htim1, c.TIM_CHANNEL_1));
        c.cubemx_bridge_tim_set_compare(&c.htim1, c.TIM_CHANNEL_1, pwm_compare);
        r[idx.pwm_compare] = pwm_compare;
    } else {
        r[idx.pwm_status] = spec.skipped;
    }

    if (comptime features.has_adc1) {
        const start = c.HAL_ADC_Start(&c.hadc1);
        if (start == c.HAL_OK) {
            const polled = c.HAL_ADC_PollForConversion(&c.hadc1, adc_poll_timeout_ms);
            r[idx.adc_status] = @intCast(polled);
            if (polled == c.HAL_OK) {
                r[idx.adc_value] = c.HAL_ADC_GetValue(&c.hadc1);
            }
        } else {
            r[idx.adc_status] = @intCast(start);
        }
    } else {
        r[idx.adc_status] = spec.skipped;
    }

    if (comptime features.has_tim3) {
        c.cubemx_bridge_enable_tim3_irq();
        r[idx.timer_start_status] = @intCast(c.HAL_TIM_Base_Start_IT(&c.htim3));
        const start_tick = c.HAL_GetTick();
        while (true) {
            const count = r[idx.timer_callback_count];
            if (count >= timer_events_wanted) break;
            if (c.HAL_GetTick() -% start_tick > timer_wait_ms) break;
        }
        r[idx.tick_end] = c.HAL_GetTick();
    } else {
        r[idx.timer_start_status] = spec.skipped;
    }

    r[idx.done] = spec.done_magic;
    while (true) {
        std.atomic.spinLoopHint();
    }
}
