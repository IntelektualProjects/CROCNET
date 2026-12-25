#include <stdint.h>

#define UART_BASE_ADDR 0x03002000

#define TB_FREQUENCY 20000000
#define TB_BAUDRATE  115200

#define UART_BYTE_ALIGN 4
#define UART_FREQ       TB_FREQUENCY
#define UART_BAUD       TB_BAUDRATE

#define UART_RBR_REG_OFFSET           (0 * UART_BYTE_ALIGN)
#define UART_THR_REG_OFFSET           (0 * UART_BYTE_ALIGN)
#define UART_INTR_ENABLE_REG_OFFSET   (1 * UART_BYTE_ALIGN)
#define UART_INTR_IDENT_REG_OFFSET    (2 * UART_BYTE_ALIGN)
#define UART_FIFO_CONTROL_REG_OFFSET  (2 * UART_BYTE_ALIGN)
#define UART_LINE_CONTROL_REG_OFFSET  (3 * UART_BYTE_ALIGN)
#define UART_MODEM_CONTROL_REG_OFFSET (4 * UART_BYTE_ALIGN)
#define UART_LINE_STATUS_REG_OFFSET   (5 * UART_BYTE_ALIGN)
#define UART_MODEM_STATUS_REG_OFFSET  (6 * UART_BYTE_ALIGN)
#define UART_SCRATCH_REG_OFFSET       (7 * UART_BYTE_ALIGN)
#define UART_DLAB_LSB_REG_OFFSET      (0 * UART_BYTE_ALIGN)
#define UART_DLAB_MSB_REG_OFFSET      (1 * UART_BYTE_ALIGN)

#define UART_LINE_STATUS_DATA_READY_BIT 0
#define UART_LINE_STATUS_THR_EMPTY_BIT 5
#define UART_LINE_STATUS_TMIT_EMPTY_BIT 6

static inline volatile uint8_t *reg8(const unsigned int base, int offs) {
    return (volatile uint8_t *)(base + offs);
}

#define UART_DIVISOR(freq, baud) ((freq) / ((baud) << 4))

void uart_init() {
    const uint16_t divisor = UART_DIVISOR(UART_FREQ, UART_BAUD);
    uint8_t dlo = (uint8_t)(divisor);
    uint8_t dhi = (uint8_t)(divisor >> 8);

    *reg8(UART_BASE_ADDR, UART_INTR_ENABLE_REG_OFFSET) = 0x00;
    *reg8(UART_BASE_ADDR, UART_LINE_CONTROL_REG_OFFSET) = 0x80;
    *reg8(UART_BASE_ADDR, UART_DLAB_LSB_REG_OFFSET) = dlo;
    *reg8(UART_BASE_ADDR, UART_DLAB_MSB_REG_OFFSET) = dhi;
    *reg8(UART_BASE_ADDR, UART_LINE_CONTROL_REG_OFFSET) = 0x03;
    *reg8(UART_BASE_ADDR, UART_FIFO_CONTROL_REG_OFFSET) = 0xC7;
    *reg8(UART_BASE_ADDR, UART_MODEM_CONTROL_REG_OFFSET) = 0x20;
}

static inline int __uart_write_ready() {
    return *reg8(UART_BASE_ADDR, UART_LINE_STATUS_REG_OFFSET) & (1 << UART_LINE_STATUS_THR_EMPTY_BIT);
}

static inline int __uart_write_idle() {
    return __uart_write_ready() &&
           *reg8(UART_BASE_ADDR, UART_LINE_STATUS_REG_OFFSET) & (1 << UART_LINE_STATUS_TMIT_EMPTY_BIT);
}

void uart_write(uint8_t byte) {
    while (!__uart_write_ready());
    *reg8(UART_BASE_ADDR, UART_THR_REG_OFFSET) = byte;
}

void uart_write_str(void *src, uint32_t len) {
    for (uint32_t i = 0; i < len; ++i)
        uart_write(((uint8_t *)src)[i]);
}

void uart_write_flush() {
    while (!__uart_write_idle());
}
volatile int *datamem_reg = (int *) 0x10000220;


int main() {
    uart_init();
    datamem_reg[0] = 0x55;
    datamem_reg[1]= 0xAA;
    datamem_reg[2] = 0x33;
    datamem_reg[3]= 0x77;
    for (int i = 0; i < 1; i++)
        uart_write('*');
    uart_write('\n');
    uart_write_flush();
    return 1;
}

