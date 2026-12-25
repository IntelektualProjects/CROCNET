// Ethernet port driver (raw Ethernet, TX + RX). Header only, kept small for
// the 512 B instruction memory: no .c file, no printf.
// Set ETH_BASE_ADDR to the address your user_pkg.sv gives the port.

#pragma once

#include <stdint.h>

#define ETH_BASE_ADDR      0x20002000u   // <-- must match user_pkg.sv

#define ETH_CTRL           0x000   // [1] RX_EN, [8] CNT_CLR
#define ETH_STATUS         0x004   // [0] TX_BUSY, [1] RX_VALID
#define ETH_IRQ_STATUS     0x008   // W1C: [0] TX_DONE [1] RX_DONE [2] RX_OVERFLOW
#define ETH_IRQ_EN         0x00C
#define ETH_OWN_MAC_LO     0x010
#define ETH_OWN_MAC_HI     0x014
#define ETH_PEER_MAC_LO    0x018
#define ETH_PEER_MAC_HI    0x01C
#define ETH_TX_LEN         0x02C
#define ETH_TX_CMD         0x030   // [0] GO
#define ETH_RX_LEN         0x034
#define ETH_RX_CMD         0x038   // [0] POP
#define ETH_ETHERTYPE      0x03C
#define ETH_CNT_OK         0x040
#define ETH_CNT_CRC        0x044
#define ETH_CNT_FILT       0x048
#define ETH_CNT_OVF        0x04C
#define ETH_CNT_LEN        0x050
#define ETH_CNT_ERR        0x054
#define ETH_ID             0x058   // reads 0xE5740001
#define ETH_CNT_TX         0x05C
#define ETH_TX_BUF         0x400   // TX buffer: write payload here while TX_BUSY = 0
#define ETH_RX_BUF         0x600   // RX buffer: read payload here while RX_VALID = 1

#define ETH_CTRL_RX_EN      (1u << 1)
#define ETH_CTRL_CNT_CLR    (1u << 8)
#define ETH_STATUS_TX_BUSY  (1u << 0)
#define ETH_STATUS_RX_VALID (1u << 1)

#define ETH_REG(off) (*(volatile uint32_t *)(ETH_BASE_ADDR + (off)))
#define eth_tx_buf   ((volatile uint32_t *)(ETH_BASE_ADDR + ETH_TX_BUF))   // word k = bytes 4k..4k+3
#define eth_rx_buf   ((volatile uint32_t *)(ETH_BASE_ADDR + ETH_RX_BUF))

static inline int      eth_tx_busy(void)  { return ETH_REG(ETH_STATUS) & ETH_STATUS_TX_BUSY; }
static inline int      eth_rx_ready(void) { return ETH_REG(ETH_STATUS) & ETH_STATUS_RX_VALID; }
static inline uint32_t eth_rx_len(void)   { return ETH_REG(ETH_RX_LEN); }
static inline void     eth_rx_pop(void)   { ETH_REG(ETH_RX_CMD) = 1; }       // give RX buffer back

// payload already written to eth_tx_buf: send len bytes
static inline void eth_tx_go(uint32_t len) { ETH_REG(ETH_TX_LEN) = len; ETH_REG(ETH_TX_CMD) = 1; }

// MAC 02:00:00:00:05:74  ->  hi = 0x0200, lo = 0x00000574  (hi byte = first on the wire)
static inline void eth_init(uint32_t own_hi, uint32_t own_lo, uint32_t peer_hi, uint32_t peer_lo) {
    ETH_REG(ETH_OWN_MAC_HI)  = own_hi;
    ETH_REG(ETH_OWN_MAC_LO)  = own_lo;
    ETH_REG(ETH_PEER_MAC_HI) = peer_hi;
    ETH_REG(ETH_PEER_MAC_LO) = peer_lo;
    ETH_REG(ETH_CTRL)        = ETH_CTRL_RX_EN | ETH_CTRL_CNT_CLR;
}
