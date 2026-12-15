# Parallax UDP packet format

This directory defines the **wire format** used for UDP-based streaming between the
host and client. The goal is to keep the packet framing minimal while still providing
enough metadata for reassembly, loss detection, and codec configuration updates.

## Overview

Every Wi-Fi UDP datagram and USB-forwarded video packet uses authenticated encryption. A 24-byte header is followed by an 8-byte sequence number, ciphertext, and a 16-byte AES-256-GCM tag. The control session delivers a fresh random key over pinned TLS.

```
0                   1                   2                   3
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-------------------------------+---------------+-------------+
|            Magic              | Version | Hdr |   Flags     |
+-------------------------------+---------------+-------------+
|                          Stream ID                            |
+---------------------------------------------------------------+
|                           Frame ID                            |
+-------------------------------+---------------+---------------+
|   Packet ID   | Packet Count  | Payload Type  |   Reserved    |
+-------------------------------+---------------+---------------+
|          Payload Length       |
+-------------------------------+
|                  Sequence number (8 bytes)                    |
+---------------------------------------------------------------+
|                 Ciphertext ... | GCM tag (16 bytes)           |
```

All multi-byte fields are **big-endian** (network byte order). The header is fixed at
24 bytes.

## Header fields

| Field | Size | Description |
| --- | --- | --- |
| Magic | 4 bytes | ASCII `PRLX` (`0x50 0x52 0x4c 0x58`). Used to validate packet framing. |
| Version | 1 byte | Protocol version `2`. Version 1 plaintext packets are rejected. |
| Header Length | 1 byte | Header size in bytes. Currently `24`. |
| Flags | 2 bytes | Bitfield describing payload semantics. |
| Stream ID | 4 bytes | Identifies a logical stream (e.g., video vs. audio). |
| Frame ID | 4 bytes | Monotonic frame counter for reassembly and timing. |
| Packet ID | 2 bytes | Index of this packet within the frame (0-based). |
| Packet Count | 2 bytes | Total number of packets in the frame. |
| Payload Type | 1 byte | Media or control payload classification. |
| Reserved | 1 byte | Must be zero; reserved for future use. |
| Payload Length | 2 bytes | Length of the plaintext media payload, excluding sequence and tag. |

## Flags

| Flag | Bit | Meaning |
| --- | --- | --- |
| `kFlagKeyFrame` | 0 | Payload includes a keyframe. |
| `kFlagConfig` | 1 | Payload includes codec configuration data (SPS/PPS/etc). |
| `kFlagEndOfFrame` | 2 | This packet is the final packet of a frame. |
| `kFlagDiscontinuity` | 3 | Indicates a reset in sequence or a dropped frame. |

## Payload types

| Type | Value | Description |
| --- | --- | --- |
| `kPayloadVideo` | `0x01` | Encoded video data. |
| `kPayloadAudio` | `0x02` | Encoded audio data. |
| `kPayloadControl` | `0x03` | Control or session metadata. |

## H.264 payload format

The host emits H.264 frames as **Annex B** byte streams. Each payload contains
start-code delimited NAL units (e.g., `00 00 00 01` prefixes). Clients should
parse the payload as Annex B and must not expect length-prefixed NALs or
container headers. SPS/PPS data may arrive either inline with keyframes or via
separate config packets, but it will always be in Annex B format.

## MTU guidance

We reserve space for the 24-byte header, 8-byte sequence and 16-byte tag and target a UDP payload size that avoids
IP fragmentation on typical networks.

- **MTU (bytes):** 1200
- **Max payload size:** `MTU - header - sequence - tag` = 1152 bytes

If the payload exceeds the maximum size, split it across multiple packets and populate
`Packet ID` / `Packet Count` accordingly.

## Versioning

Increment the version when header fields or semantics change. For forward compatibility,
receivers should ignore unknown flag bits and payload types, and should drop packets with
an unexpected `Magic` value.

## Authentication and replay protection

The nonce is the four network-order stream ID bytes followed by the eight network-order sequence bytes. The header and sequence together are AES-GCM associated data. The sequence is allocated atomically across every stream and worker in the control session and is never reset when a stream stops, restarts, changes target, or switches transport. A new authenticated session receives a freshly generated random key, so its sequence may restart. The sender stops on sequence exhaustion. The receiver authenticates before parsing and uses a per-stream sliding replay window shared across receiver restarts. The USB bridge forwards the exact same encrypted packets unchanged.

`secure_video_fixture.txt` contains a shared Rust/Kotlin interoperability vector. A benchmark receiver must authenticate and decrypt this exact format with the session key before consuming any video data; plaintext benchmark paths are not supported.
