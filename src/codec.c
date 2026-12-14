#include "mruby-bindata/codec.h"

#include <string.h>

static int
valid_width(size_t width)
{
  return width == 1 || width == 2 || width == 4 || width == 8;
}

static int
valid_order(bd_byte_order order)
{
  return order == BD_LITTLE_ENDIAN || order == BD_BIG_ENDIAN;
}

void
bd_reader_init(bd_reader *reader, const void *data, size_t length)
{
  if (reader == NULL) return;
  reader->data = (const uint8_t *)data;
  reader->length = length;
  reader->position = 0;
  reader->status = data == NULL && length != 0 ? BD_INVALID_ARGUMENT : BD_OK;
}

void
bd_writer_init(bd_writer *writer, void *data, size_t length)
{
  if (writer == NULL) return;
  writer->data = (uint8_t *)data;
  writer->length = length;
  writer->position = 0;
  writer->status = data == NULL && length != 0 ? BD_INVALID_ARGUMENT : BD_OK;
}

size_t
bd_reader_remaining(const bd_reader *reader)
{
  if (reader == NULL || reader->status != BD_OK ||
      reader->position > reader->length ||
      (reader->data == NULL && reader->length != 0)) return 0;
  return reader->length - reader->position;
}

size_t
bd_writer_remaining(const bd_writer *writer)
{
  if (writer == NULL || writer->status != BD_OK ||
      writer->position > writer->length ||
      (writer->data == NULL && writer->length != 0)) return 0;
  return writer->length - writer->position;
}

static bd_status
reader_check(bd_reader *reader, size_t length)
{
  if (reader == NULL) return BD_INVALID_ARGUMENT;
  if (reader->status != BD_OK) return reader->status;
  if (reader->position > reader->length ||
      (reader->data == NULL && reader->length != 0)) {
    reader->status = BD_INVALID_ARGUMENT;
  }
  /* Subtraction after checking position avoids size_t addition overflow. */
  else if (length > reader->length - reader->position) {
    reader->status = BD_SHORT_BUFFER;
  }
  return reader->status;
}

static bd_status
writer_check(bd_writer *writer, size_t length)
{
  if (writer == NULL) return BD_INVALID_ARGUMENT;
  if (writer->status != BD_OK) return writer->status;
  if (writer->position > writer->length ||
      (writer->data == NULL && writer->length != 0)) {
    writer->status = BD_INVALID_ARGUMENT;
  }
  else if (length > writer->length - writer->position) {
    writer->status = BD_SHORT_BUFFER;
  }
  return writer->status;
}

bd_status
bd_read_uint(bd_reader *reader, size_t width,
             bd_byte_order order, uint64_t *value)
{
  uint64_t result = 0;
  size_t i;

  if (reader == NULL) return BD_INVALID_ARGUMENT;
  if (reader->status != BD_OK) return reader->status;
  if (value == NULL || !valid_width(width) || !valid_order(order)) {
    return reader->status = BD_INVALID_ARGUMENT;
  }
  if (reader_check(reader, width) != BD_OK) return reader->status;

  for (i = 0; i < width; ++i) {
    size_t shift = (order == BD_LITTLE_ENDIAN ? i : width - 1 - i) * 8;
    result |= (uint64_t)reader->data[reader->position + i] << shift;
  }
  reader->position += width;
  *value = result;
  return BD_OK;
}

bd_status
bd_write_uint(bd_writer *writer, size_t width,
              bd_byte_order order, uint64_t value)
{
  size_t i;

  if (writer == NULL) return BD_INVALID_ARGUMENT;
  if (writer->status != BD_OK) return writer->status;
  if (!valid_width(width) || !valid_order(order)) {
    return writer->status = BD_INVALID_ARGUMENT;
  }
  /* Never shift by 64. An 8-byte field can represent every uint64_t. */
  if (width < 8 && (value >> (width * 8)) != 0) {
    return writer->status = BD_OUT_OF_RANGE;
  }
  if (writer_check(writer, width) != BD_OK) return writer->status;

  for (i = 0; i < width; ++i) {
    size_t shift = (order == BD_LITTLE_ENDIAN ? i : width - 1 - i) * 8;
    writer->data[writer->position + i] = (uint8_t)(value >> shift);
  }
  writer->position += width;
  return BD_OK;
}

bd_status
bd_read_bytes(bd_reader *reader, void *destination, size_t length)
{
  if (reader == NULL) return BD_INVALID_ARGUMENT;
  if (reader->status != BD_OK) return reader->status;
  if (destination == NULL && length != 0) {
    return reader->status = BD_INVALID_ARGUMENT;
  }
  if (reader_check(reader, length) != BD_OK) return reader->status;

  if (length != 0) memmove(destination, reader->data + reader->position, length);
  reader->position += length;
  return BD_OK;
}

bd_status
bd_write_bytes(bd_writer *writer, const void *source, size_t length)
{
  if (writer == NULL) return BD_INVALID_ARGUMENT;
  if (writer->status != BD_OK) return writer->status;
  if (source == NULL && length != 0) {
    return writer->status = BD_INVALID_ARGUMENT;
  }
  if (writer_check(writer, length) != BD_OK) return writer->status;

  if (length != 0) memmove(writer->data + writer->position, source, length);
  writer->position += length;
  return BD_OK;
}
