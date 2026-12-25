// Ethernet loopback test for WPI180Dcroc.
// Needs tb_chip.sv to wire the chip's TX pads back to its RX pads:
//   TXD0 -> RXD0, TXD1 -> RXD1, TX_EN -> CRS_DV
// The port sends a 64-byte frame to itself (own MAC = peer MAC, so its own
// receive filter accepts it), then checks every byte that came back.
// Returns 1 on success (like helloworld); 2..6 = which check failed.

#include "eth.h"

#define TIMEOUT 200000

int main(void) {
    if (ETH_REG(ETH_ID) != 0xE5740001) return 2;           // port answers at ETH_BASE_ADDR

    eth_init(0x0200, 0x00000574, 0x0200, 0x00000574);      // own = peer = 02:00:00:00:05:74

    for (uint32_t i = 0; i < 16; i++)                      // 64 B payload: word i = A5 00 i i
        eth_tx_buf[i] = 0xA5000000u | (i << 8) | i;
    eth_tx_go(64);

    uint32_t t = 0;
    while (!eth_rx_ready())                                // wait for the frame to come back
        if (++t == TIMEOUT) return 3;

    if (eth_rx_len() != 64) return 4;
    for (uint32_t i = 0; i < 16; i++)
        if (eth_rx_buf[i] != (0xA5000000u | (i << 8) | i)) return 5;
    eth_rx_pop();

    if (ETH_REG(ETH_CNT_OK) != 1 || ETH_REG(ETH_CNT_TX) != 1) return 6;
    return 1;
}
