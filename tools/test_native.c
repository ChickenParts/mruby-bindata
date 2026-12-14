#include "mruby-bindata/codec.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static const size_t widths[] = {1, 2, 3, 4, 5, 6, 7, 8};
static const bd_byte_order orders[] = {BD_LITTLE_ENDIAN, BD_BIG_ENDIAN};

static void
check_vector(uint64_t value, size_t width, bd_byte_order order,
             const uint8_t *expected)
{
  size_t offset;
  for (offset = 0; offset < 8; ++offset) {
    uint8_t buffer[24];
    bd_writer writer;
    bd_reader reader;
    uint64_t decoded = 0;
    size_t i;

    memset(buffer, 0xa5, sizeof buffer);
    bd_writer_init(&writer, buffer + offset, width);
    assert(bd_writer_remaining(&writer) == width);
    assert(bd_write_uint(&writer, width, order, value) == BD_OK);
    assert(writer.position == width);
    assert(bd_writer_remaining(&writer) == 0);
    assert(memcmp(buffer + offset, expected, width) == 0);
    for (i = 0; i < offset; ++i) assert(buffer[i] == 0xa5);
    for (i = offset + width; i < sizeof buffer; ++i) assert(buffer[i] == 0xa5);

    bd_reader_init(&reader, buffer + offset, width);
    assert(bd_reader_remaining(&reader) == width);
    assert(bd_read_uint(&reader, width, order, &decoded) == BD_OK);
    assert(decoded == value);
    assert(reader.position == width);
    assert(bd_reader_remaining(&reader) == 0);
  }
}

static void
test_integer_vectors(void)
{
  static const uint8_t one[] = {0xef};
  static const uint8_t two_le[] = {0xef, 0xcd};
  static const uint8_t two_be[] = {0xcd, 0xef};
  static const uint8_t three_le[] = {0xef, 0xcd, 0xab};
  static const uint8_t three_be[] = {0xab, 0xcd, 0xef};
  static const uint8_t four_le[] = {0xef, 0xcd, 0xab, 0x89};
  static const uint8_t four_be[] = {0x89, 0xab, 0xcd, 0xef};
  static const uint8_t five_le[] = {0xef, 0xcd, 0xab, 0x89, 0x67};
  static const uint8_t five_be[] = {0x67, 0x89, 0xab, 0xcd, 0xef};
  static const uint8_t six_le[] = {0xef, 0xcd, 0xab, 0x89, 0x67, 0x45};
  static const uint8_t six_be[] = {0x45, 0x67, 0x89, 0xab, 0xcd, 0xef};
  static const uint8_t seven_le[] = {0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23};
  static const uint8_t seven_be[] = {0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef};
  static const uint8_t eight_le[] = {0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01};
  static const uint8_t eight_be[] = {0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef};
  static const uint8_t ascii_data[] = {0x44, 0x41, 0x54, 0x41};
  static const uint8_t zero[8] = {0};
  static const uint8_t maximum[8] = {255, 255, 255, 255, 255, 255, 255, 255};
  size_t w, o;

  check_vector(UINT64_C(0xef), 1, BD_LITTLE_ENDIAN, one);
  check_vector(UINT64_C(0xef), 1, BD_BIG_ENDIAN, one);
  check_vector(UINT64_C(0xcdef), 2, BD_LITTLE_ENDIAN, two_le);
  check_vector(UINT64_C(0xcdef), 2, BD_BIG_ENDIAN, two_be);
  check_vector(UINT64_C(0xabcdef), 3, BD_LITTLE_ENDIAN, three_le);
  check_vector(UINT64_C(0xabcdef), 3, BD_BIG_ENDIAN, three_be);
  check_vector(UINT64_C(0x89abcdef), 4, BD_LITTLE_ENDIAN, four_le);
  check_vector(UINT64_C(0x89abcdef), 4, BD_BIG_ENDIAN, four_be);
  check_vector(UINT64_C(0x6789abcdef), 5, BD_LITTLE_ENDIAN, five_le);
  check_vector(UINT64_C(0x6789abcdef), 5, BD_BIG_ENDIAN, five_be);
  check_vector(UINT64_C(0x456789abcdef), 6, BD_LITTLE_ENDIAN, six_le);
  check_vector(UINT64_C(0x456789abcdef), 6, BD_BIG_ENDIAN, six_be);
  check_vector(UINT64_C(0x23456789abcdef), 7, BD_LITTLE_ENDIAN, seven_le);
  check_vector(UINT64_C(0x23456789abcdef), 7, BD_BIG_ENDIAN, seven_be);
  check_vector(UINT64_C(0x0123456789abcdef), 8, BD_LITTLE_ENDIAN, eight_le);
  check_vector(UINT64_C(0x0123456789abcdef), 8, BD_BIG_ENDIAN, eight_be);
  check_vector(UINT64_C(0x41544144), 4, BD_LITTLE_ENDIAN, ascii_data);

  for (w = 0; w < sizeof widths / sizeof widths[0]; ++w) {
    uint64_t max = widths[w] == 8 ? UINT64_MAX : (UINT64_C(1) << (widths[w] * 8)) - 1;
    for (o = 0; o < sizeof orders / sizeof orders[0]; ++o) {
      check_vector(0, widths[w], orders[o], zero);
      check_vector(max, widths[w], orders[o], maximum);
    }
  }
}

static void
test_truncation_and_sticky_errors(void)
{
  size_t w, o, length;
  for (w = 0; w < sizeof widths / sizeof widths[0]; ++w) {
    for (o = 0; o < sizeof orders / sizeof orders[0]; ++o) {
      for (length = 0; length < widths[w]; ++length) {
        uint8_t buffer[16], original[16];
        uint64_t value = UINT64_C(0xfedcba9876543210);
        bd_reader reader;
        bd_writer writer;

        memset(buffer, 0x5a, sizeof buffer);
        memcpy(original, buffer, sizeof buffer);
        bd_reader_init(&reader, buffer + 1, length);
        assert(bd_read_uint(&reader, widths[w], orders[o], &value) == BD_SHORT_BUFFER);
        assert(value == UINT64_C(0xfedcba9876543210));
        assert(reader.position == 0);
        assert(bd_reader_remaining(&reader) == 0);
        assert(bd_read_bytes(&reader, NULL, 0) == BD_SHORT_BUFFER);
        assert(bd_read_uint(&reader, 0, orders[o], NULL) == BD_SHORT_BUFFER);

        bd_writer_init(&writer, buffer + 1, length);
        assert(bd_write_uint(&writer, widths[w], orders[o], 0) == BD_SHORT_BUFFER);
        assert(writer.position == 0);
        assert(bd_writer_remaining(&writer) == 0);
        assert(bd_write_bytes(&writer, NULL, 0) == BD_SHORT_BUFFER);
        assert(bd_write_uint(&writer, 0, orders[o], 0) == BD_SHORT_BUFFER);
        assert(memcmp(buffer, original, sizeof buffer) == 0);
      }
    }
  }
}

static void
test_argument_and_range_errors(void)
{
  static const size_t invalid_widths[] = {0, 9, SIZE_MAX};
  uint8_t buffer[16], original[16];
  uint64_t value = 123;
  bd_reader reader;
  bd_writer writer;
  size_t i;

  memset(buffer, 0x5a, sizeof buffer);
  memcpy(original, buffer, sizeof buffer);
  for (i = 0; i < sizeof invalid_widths / sizeof invalid_widths[0]; ++i) {
    bd_reader_init(&reader, buffer, sizeof buffer);
    assert(bd_read_uint(&reader, invalid_widths[i], BD_LITTLE_ENDIAN, &value) == BD_INVALID_ARGUMENT);
    assert(reader.position == 0 && value == 123);
    bd_writer_init(&writer, buffer, sizeof buffer);
    assert(bd_write_uint(&writer, invalid_widths[i], BD_BIG_ENDIAN, 0) == BD_INVALID_ARGUMENT);
    assert(writer.position == 0);
  }
  for (i = 0; i < sizeof widths / sizeof widths[0] - 1; ++i) {
    bd_writer_init(&writer, buffer, sizeof buffer);
    assert(bd_write_uint(&writer, widths[i], BD_LITTLE_ENDIAN,
                         UINT64_C(1) << (widths[i] * 8)) == BD_OUT_OF_RANGE);
    assert(writer.position == 0);
    assert(bd_write_uint(&writer, widths[i], BD_LITTLE_ENDIAN, 0) == BD_OUT_OF_RANGE);
  }
  bd_reader_init(&reader, buffer, sizeof buffer);
  assert(bd_read_uint(&reader, 1, (bd_byte_order)0, &value) == BD_INVALID_ARGUMENT);
  bd_writer_init(&writer, buffer, sizeof buffer);
  assert(bd_write_uint(&writer, 1, (bd_byte_order)0, 0) == BD_INVALID_ARGUMENT);
  bd_reader_init(&reader, buffer, sizeof buffer);
  assert(bd_read_uint(&reader, 1, BD_LITTLE_ENDIAN, NULL) == BD_INVALID_ARGUMENT);
  bd_reader_init(&reader, buffer, sizeof buffer);
  assert(bd_read_bytes(&reader, NULL, 1) == BD_INVALID_ARGUMENT);
  bd_writer_init(&writer, buffer, sizeof buffer);
  assert(bd_write_bytes(&writer, NULL, 1) == BD_INVALID_ARGUMENT);
  assert(memcmp(buffer, original, sizeof buffer) == 0);

  bd_reader_init(&reader, NULL, 1);
  assert(reader.status == BD_INVALID_ARGUMENT);
  assert(bd_read_uint(&reader, 1, BD_LITTLE_ENDIAN, &value) == BD_INVALID_ARGUMENT);
  bd_writer_init(&writer, NULL, 1);
  assert(writer.status == BD_INVALID_ARGUMENT);
  assert(bd_write_uint(&writer, 1, BD_LITTLE_ENDIAN, 0) == BD_INVALID_ARGUMENT);
  bd_reader_init(&reader, NULL, 0);
  bd_writer_init(&writer, NULL, 0);
  assert(bd_read_bytes(&reader, NULL, 0) == BD_OK);
  assert(bd_write_bytes(&writer, NULL, 0) == BD_OK);
  assert(bd_reader_remaining(&reader) == 0);
  assert(bd_writer_remaining(&writer) == 0);
  assert(bd_read_uint(&reader, 1, BD_LITTLE_ENDIAN, &value) == BD_SHORT_BUFFER);
  assert(bd_write_uint(&writer, 1, BD_LITTLE_ENDIAN, 0) == BD_SHORT_BUFFER);

  bd_reader_init(NULL, NULL, 0);
  bd_writer_init(NULL, NULL, 0);
  assert(bd_reader_remaining(NULL) == 0);
  assert(bd_writer_remaining(NULL) == 0);
  assert(bd_read_uint(NULL, 1, BD_LITTLE_ENDIAN, &value) == BD_INVALID_ARGUMENT);
  assert(bd_write_uint(NULL, 1, BD_LITTLE_ENDIAN, 0) == BD_INVALID_ARGUMENT);
  assert(bd_read_bytes(NULL, buffer, 0) == BD_INVALID_ARGUMENT);
  assert(bd_write_bytes(NULL, buffer, 0) == BD_INVALID_ARGUMENT);
}

static void
test_large_lengths_and_corrupt_positions(void)
{
  uint8_t buffer[16], original[16], destination[16];
  bd_reader reader;
  bd_writer writer;
  uint64_t value = 123;

  memset(buffer, 0x5a, sizeof buffer);
  memset(destination, 0xa5, sizeof destination);
  memcpy(original, buffer, sizeof buffer);
  bd_reader_init(&reader, buffer, sizeof buffer);
  bd_writer_init(&writer, buffer, sizeof buffer);
  reader.position = writer.position = 1;
  assert(bd_read_bytes(&reader, destination, SIZE_MAX) == BD_SHORT_BUFFER);
  assert(bd_write_bytes(&writer, destination, SIZE_MAX) == BD_SHORT_BUFFER);
  assert(reader.position == 1 && writer.position == 1);
  assert(memcmp(buffer, original, sizeof buffer) == 0);
  assert(destination[0] == 0xa5 && destination[15] == 0xa5);

  bd_reader_init(&reader, buffer, sizeof buffer);
  bd_writer_init(&writer, buffer, sizeof buffer);
  reader.position = writer.position = SIZE_MAX;
  assert(bd_reader_remaining(&reader) == 0);
  assert(bd_writer_remaining(&writer) == 0);
  assert(bd_read_uint(&reader, 1, BD_BIG_ENDIAN, &value) == BD_INVALID_ARGUMENT);
  assert(bd_write_uint(&writer, 1, BD_BIG_ENDIAN, 0) == BD_INVALID_ARGUMENT);
  assert(value == 123);
  assert(memcmp(buffer, original, sizeof buffer) == 0);
}

static void
test_byte_operations_and_sequences(void)
{
  const uint8_t payload[] = {'A', 0, 'B', 0xff};
  const uint8_t expected[] = {4, 0, 'A', 0, 'B', 0xff, 0x01, 0x02, 0x03, 0x04};
  uint8_t buffer[10], decoded[4];
  uint8_t overlap[] = {1, 2, 3, 4, 5};
  uint8_t untouched[4] = {6, 7, 8, 9};
  bd_reader reader;
  bd_writer writer;
  uint64_t value;

  bd_writer_init(&writer, buffer, sizeof buffer);
  assert(bd_write_uint(&writer, 2, BD_LITTLE_ENDIAN, sizeof payload) == BD_OK);
  assert(bd_write_bytes(&writer, payload, sizeof payload) == BD_OK);
  assert(bd_write_uint(&writer, 4, BD_BIG_ENDIAN, UINT64_C(0x01020304)) == BD_OK);
  assert(writer.position == sizeof buffer);
  assert(memcmp(buffer, expected, sizeof buffer) == 0);

  bd_reader_init(&reader, buffer, sizeof buffer);
  assert(bd_read_uint(&reader, 2, BD_LITTLE_ENDIAN, &value) == BD_OK && value == 4);
  assert(bd_read_bytes(&reader, decoded, sizeof decoded) == BD_OK);
  assert(memcmp(decoded, payload, sizeof payload) == 0);
  assert(bd_read_uint(&reader, 4, BD_BIG_ENDIAN, &value) == BD_OK && value == UINT64_C(0x01020304));
  assert(reader.position == sizeof buffer);
  assert(bd_read_bytes(&reader, untouched, 1) == BD_SHORT_BUFFER);
  assert(untouched[0] == 6);

  bd_writer_init(&writer, overlap + 1, 4);
  assert(bd_write_bytes(&writer, overlap, 4) == BD_OK);
  assert(memcmp(overlap, "\x01\x01\x02\x03\x04", 5) == 0);
  bd_reader_init(&reader, overlap + 1, 4);
  assert(bd_read_bytes(&reader, overlap, 4) == BD_OK);
  assert(memcmp(overlap, "\x01\x02\x03\x04\x04", 5) == 0);

  /* Reinitialization recovers from a sticky failure. */
  bd_reader_init(&reader, payload, sizeof payload);
  assert(bd_read_bytes(&reader, decoded, sizeof decoded) == BD_OK);
  bd_writer_init(&writer, decoded, sizeof decoded);
  assert(bd_write_bytes(&writer, payload, sizeof payload) == BD_OK);
}

int
main(void)
{
  test_integer_vectors();
  test_truncation_and_sticky_errors();
  test_argument_and_range_errors();
  test_large_lengths_and_corrupt_positions();
  test_byte_operations_and_sequences();
  puts("native codec tests passed (vectors, bounds, range, alignment and sticky errors)");
  return 0;
}
