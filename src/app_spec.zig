const std = @import("std");

pub const Peripheral = struct {
    option: []const u8,
    init_prefix: []const u8,
    handle: []const u8,
    handle_type: []const u8,
    module_macro: []const u8,
    verify_kind: []const u8,
    status_field: []const u8,
    detail_field: []const u8 = "",
    extra_field: []const u8 = "",
};

pub const peripherals = [_]Peripheral{
    .{
        .option = "has_i2c1",
        .init_prefix = "I2C1",
        .handle = "hi2c1",
        .handle_type = "I2C_HandleTypeDef",
        .module_macro = "HAL_I2C_MODULE_ENABLED",
        .verify_kind = "i2c",
        .status_field = "i2c_status",
    },
    .{
        .option = "has_spi1",
        .init_prefix = "SPI1",
        .handle = "hspi1",
        .handle_type = "SPI_HandleTypeDef",
        .module_macro = "HAL_SPI_MODULE_ENABLED",
        .verify_kind = "spi",
        .status_field = "spi_status",
        .detail_field = "spi_rx",
    },
    .{
        .option = "has_usart1",
        .init_prefix = "USART1",
        .handle = "huart1",
        .handle_type = "UART_HandleTypeDef",
        .module_macro = "HAL_UART_MODULE_ENABLED",
        .verify_kind = "uart",
        .status_field = "uart_status",
        .detail_field = "uart_len",
    },
    .{
        .option = "has_tim1",
        .init_prefix = "TIM1",
        .handle = "htim1",
        .handle_type = "TIM_HandleTypeDef",
        .module_macro = "HAL_TIM_MODULE_ENABLED",
        .verify_kind = "pwm",
        .status_field = "pwm_status",
        .detail_field = "pwm_compare",
    },
    .{
        .option = "has_adc1",
        .init_prefix = "ADC1",
        .handle = "hadc1",
        .handle_type = "ADC_HandleTypeDef",
        .module_macro = "HAL_ADC_MODULE_ENABLED",
        .verify_kind = "adc",
        .status_field = "adc_status",
        .detail_field = "adc_value",
    },
    .{
        .option = "has_tim3",
        .init_prefix = "TIM3",
        .handle = "htim3",
        .handle_type = "TIM_HandleTypeDef",
        .module_macro = "HAL_TIM_MODULE_ENABLED",
        .verify_kind = "timer",
        .status_field = "timer_start_status",
        .detail_field = "timer_irq_count",
        .extra_field = "timer_callback_count",
    },
};

pub const result_fields = [_][]const u8{
    "magic",
    "done",
    "i2c_status",
    "spi_status",
    "spi_rx",
    "uart_status",
    "uart_len",
    "pwm_status",
    "pwm_compare",
    "adc_status",
    "adc_value",
    "timer_start_status",
    "timer_irq_count",
    "timer_callback_count",
    "zig_simd_check",
    "tick_end",
};

pub fn fieldIndex(comptime name: []const u8) comptime_int {
    inline for (result_fields, 0..) |field, index| {
        if (comptime std.mem.eql(u8, field, name)) return index;
    }
    @compileError("unknown result field: " ++ name);
}

pub const magic: u32 = 0x434d_5a47; // "CMZG"
pub const done_magic: u32 = 0x600d_0001;
pub const skipped: u32 = 0xFFFF_FFFE;
pub const sentinel_base: u32 = 0xdead_0000;
pub const i2c_initial_sentinel: u32 = sentinel_base | 1;
pub const zig_check_expected: u32 = 222;
pub const expected_uart_len: u32 = 9;
pub const expected_pwm_compare: u32 = 32768;
pub const adc_max: u32 = 4095;
pub const timer_events_min: u32 = 3;
