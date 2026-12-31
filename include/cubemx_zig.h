/* C surface visible to Zig via @cImport("cubemx_zig.h").
 * Includes the generated CubeMX headers so HAL types, constants and functions
 * are imported directly from the C project instead of being duplicated in Zig.
 */
#pragma once
#include "cubemx_app.h"

void cubemx_bridge_init(void);

#ifdef HAL_TIM_MODULE_ENABLED
void cubemx_bridge_tim_set_compare(TIM_HandleTypeDef *h, uint32_t channel, uint32_t value);
uint32_t cubemx_bridge_tim_get_counter(TIM_HandleTypeDef *h);
#endif

void cubemx_bridge_enable_tim3_irq(void);
