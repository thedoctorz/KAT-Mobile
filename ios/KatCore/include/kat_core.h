/*
 * KAT core C ABI — the Swift app's interface to the Rust signal core (libkat_rx.a), declared in
 * src/capi.rs. Strings returned here are heap CStrings the caller frees with kat_string_free; byte
 * buffers with kat_bytes_free. Session handles are opaque; open/close in pairs.
 *
 * JSON shapes match the Android app's serde types (so both UIs stay in step):
 *   kat_catalog()        -> [{ "name", "rf", "coding", "format" }, ...]
 *   kat_decode()         -> [{ "name", "bits", "integrity", "decode": { ... } }, ...]
 *   kat_netrf_poll()     -> { "active": bool, "powerDb": number, "bursts": [ { "modulation",
 *                             "pulses":[i32], "snrDb", "offsetHz", "startSample", "endSample" } ] }
 *   kat_netrf_stats()    -> { "droppedPackets", "radioShortfalls", "frequency" }
 */

#ifndef KAT_CORE_H
#define KAT_CORE_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A heap byte buffer (e.g. transmit IQ). Free with kat_bytes_free. */
typedef struct KatBytes {
    uint8_t *data;
    size_t len;
} KatBytes;

/* Opaque session handles. */
typedef struct BleStreamHandle BleStreamHandle;
typedef struct NetRfHandle NetRfHandle;

/* ---- memory ---- */
void kat_string_free(char *p);
void kat_bytes_free(KatBytes b);

/* ---- core ---- */
char *kat_core_version(void);
char *kat_set_config_dir(const char *dir);
char *kat_catalog(void);
char *kat_decode(const int32_t *pulses, size_t len, uint64_t frequency, bool fm, bool receive_path);
char *kat_tx_actions(const char *decode_json);
char *kat_tx_plan(const char *request_json);
char *kat_export_preset(const char *request_json);
char *kat_key_search(const char *decode_json);
char *kat_fob_decode(const char *text);
KatBytes kat_tx_iq(const int32_t *pulses, size_t len, bool fsk, double deviation_hz);

/* ---- Flipper over Bluetooth (CoreBluetooth drives the GATT link) ---- */
char *kat_ble_transmission(const int32_t *pulses, size_t len, uint32_t frequency, bool fsk, double deviation_hz);
char *kat_ble_rx_preset(uint8_t role, const char *name);
BleStreamHandle *kat_ble_stream_open(uint32_t frequency, bool fm, uint8_t receiver);
char *kat_ble_stream_reply(BleStreamHandle *handle, const uint8_t *reply, size_t len);
char *kat_ble_stream_flush(BleStreamHandle *handle);
void kat_ble_stream_close(BleStreamHandle *handle);

/* ---- HackRF over NetRF (USB-C / CDC-NCM; receive only) ---- */
NetRfHandle *kat_netrf_open(const char *ip, uint32_t frequency_hz, uint32_t sample_rate,
                            uint8_t lna_db, uint8_t vga_db, bool amp);
char *kat_netrf_poll(NetRfHandle *handle, size_t max_packets);
bool kat_netrf_tune(NetRfHandle *handle, uint32_t frequency_hz);
char *kat_netrf_stats(NetRfHandle *handle);
void kat_netrf_close(NetRfHandle *handle);

#ifdef __cplusplus
}
#endif

#endif /* KAT_CORE_H */
