#ifndef MRUBY_BINDATA_CODEC_H
#define MRUBY_BINDATA_CODEC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* All offsets and lengths are bytes. No native structure layout is serialized. */
typedef enum bd_status {
  BD_OK = 0,
  BD_INVALID_ARGUMENT,
  BD_SHORT_BUFFER,
  BD_OUT_OF_RANGE
} bd_status;

typedef enum bd_byte_order {
  BD_LITTLE_ENDIAN = 1,
  BD_BIG_ENDIAN = 2
} bd_byte_order;

typedef struct bd_reader {
  const uint8_t *data;
  size_t length;
  size_t position;
  bd_status status;
} bd_reader;

typedef struct bd_writer {
  uint8_t *data;
  size_t length;
  size_t position;
  bd_status status;
} bd_writer;

/* A NULL buffer is valid only with length == 0. Init resets any previous error. */
void bd_reader_init(bd_reader *reader, const void *data, size_t length);
void bd_writer_init(bd_writer *writer, void *data, size_t length);

/* A failed or invalid cursor has zero available bytes. */
size_t bd_reader_remaining(const bd_reader *reader);
size_t bd_writer_remaining(const bd_writer *writer);

/*
 * Every operation is atomic: failure preserves the position and output bytes
 * (or output integer). The first error is sticky until the cursor is reinitialized.
 * Integer width must be in 1..8 bytes. Values that do not fit are rejected.
 * Signed values use the same wire representation; convert two's-complement bits
 * to/from uint64_t in the caller without casting the input buffer to a structure.
 */
bd_status bd_read_uint(bd_reader *reader, size_t width,
                       bd_byte_order order, uint64_t *value);
bd_status bd_write_uint(bd_writer *writer, size_t width,
                        bd_byte_order order, uint64_t value);

/* Zero-length operations allow a NULL source/destination. Overlap is supported. */
bd_status bd_read_bytes(bd_reader *reader, void *destination, size_t length);
bd_status bd_write_bytes(bd_writer *writer, const void *source, size_t length);

#ifdef __cplusplus
}
#endif

#endif
