/**
 * @file lowmac.h
 * @brief API for communication between the High-MAC and Low-MAC layers.
 *
 * This header defines the interface for the Low-MAC to pass received
 * packets up to the High-MAC layer and for the High-MAC to request
 * packet transmissions from the Low-MAC.
 */

#ifndef _LOWMAC_H
#define _LOWMAC_H

#include <linux/types.h>
#include <linux/skbuff.h>

/**
 * This structure is passed from the PHY/Low-MAC layer to the High-MAC layer
 * and is stored in the socket buffer's control buffer (skb->cb).
 * Its total size must not exceed 48 bytes.
 */
struct phy_rx_status {
	u64 timestamp;  	/**< RX timestamp in nanoseconds */
	u16 station_id;  	/**< Source station identifier at the PHY layer */
	u8 rssi; 			/**< Received Signal Strength Indicator */
	u8 power_level; 	/**< Received power level */
};

/**
 * This structure is passed from the High-MAC layer to the Low-MAC layer
 * and is stored in the socket buffer's control buffer (skb->cb).
 * Its total size must not exceed 48 bytes.
 */
struct phy_tx_info {
	u16 station_id;  	/**< Destination station identifier at the PHY layer */
};

/**
 * @param[in] skb: Pointer to the received socket buffer. The callee takes
 *                 ownership of the skb and is responsible for freeing it.
 *
 * This callback is invoked by the Low-MAC when a packet is received.
 * The skb contains the received packet, and its control buffer (skb->cb)
 * carries a struct phy_rx_status with PHY receive metadata.
 */
typedef void (*phy_rx_callback)(struct sk_buff *skb);

/**
 * phy_rx_cb_register() - Register a PHY RX callback.
 * @param[in] cb: Callback function pointer.
 *
 * Registers a callback function that the Low-MAC will invoke for each
 * packet received with a correct CRC. This notifies the High-MAC of
 * incoming data.
 *
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_rx_cb_register(phy_rx_callback cb);

/**
 * @brief Request the Low-MAC to transmit a packet.
 * @param[in] skb: Pointer to the socket buffer containing the packet to transmit.
 *                 skb->cb should contain a struct phy_tx_info with transmission parameters.
 *                 The Low-MAC layer takes ownership of the skb and is responsible for freeing it after transmission.
 *
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_tx(struct sk_buff *skb);

/**
 * @brief Set RF frequency.
 * @param[in] freq_khz: RF frequency in KHz.
 *
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_channel_set(u32 freq_khz);

/**
 * @brief Set transmit power.
 * @param[in] dbm: Transmit power in dBm.
 *
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_tx_power_set(u8 dbm);

/**
 * @brief Get current link state.
 * @param[out] is_up: 0: PHY layer is down, nonzero: PHY layer is up.
 *
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_link_state_get(int *is_up);

/**
 * @brief Get PHY temperature.
 * @param[out] celsius: The rounded temperature in Celsius.
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_temperature_get(int *celsius);

/**
 * @brief Enable or disable random backoff at Low-MAC layer.
 * @param[in] enable: 0: disable random backoff, nonzero: enable random backoff.
 * @ret 0 on success, or a negative error code on failure.
 */
int low_mac_backoff_set(int enable);

/**
 * @brief Change PHY MCS.
 * @param[in] mcs: MCS code (0 ~ 15).
 * @ret 0 on success, or a negative error code on failure.
 */
int phy_mcs_set(int mcs);
#endif  /* _LOWMAC_H */
