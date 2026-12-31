/* Application-owned C hooks for the generated Zig/C bridge. */
#include "main.h"

#ifdef HAL_TIM_MODULE_ENABLED
void cubemx_bridge_tim_set_compare(TIM_HandleTypeDef *h, uint32_t channel, uint32_t value)
{
    __HAL_TIM_SET_COMPARE(h, channel, value);
}

uint32_t cubemx_bridge_tim_get_counter(TIM_HandleTypeDef *h)
{
    return __HAL_TIM_GET_COUNTER(h);
}
#endif

#if defined(TIM3_BASE) && defined(HAL_TIM_MODULE_ENABLED)
void cubemx_bridge_enable_tim3_irq(void)
{
    HAL_NVIC_SetPriority(TIM3_IRQn, 5, 0);
    HAL_NVIC_EnableIRQ(TIM3_IRQn);
}
#else
void cubemx_bridge_enable_tim3_irq(void) {}
#endif
