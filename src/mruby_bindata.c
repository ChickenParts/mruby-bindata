#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>

#include "mruby-bindata/codec.h"

/* Keep the interface independent of mruby's internal bigint representation.
 * Four low-first 16-bit limbs can be represented losslessly on MRB_INT32 too.
 */
static size_t
get_width(mrb_state *mrb, mrb_value value)
{
  mrb_int width;

  if (!mrb_integer_p(value)) {
    mrb_raise(mrb, E_TYPE_ERROR, "integer width must be an Integer");
  }
  width = mrb_integer(value);
  if (width != 1 && width != 2 && width != 4 && width != 8) {
    mrb_raise(mrb, E_ARGUMENT_ERROR, "integer width must be 1, 2, 4 or 8 bytes");
  }
  return (size_t)width;
}

static bd_byte_order
get_order(mrb_state *mrb, mrb_value value)
{
  mrb_sym name;

  if (!mrb_symbol_p(value)) {
    mrb_raise(mrb, E_TYPE_ERROR, "byte order must be a Symbol");
  }
  name = mrb_symbol(value);
  if (name == mrb_intern_lit(mrb, "little")) return BD_LITTLE_ENDIAN;
  if (name == mrb_intern_lit(mrb, "big")) return BD_BIG_ENDIAN;
  mrb_raise(mrb, E_ARGUMENT_ERROR, "byte order must be :little or :big");
  return BD_LITTLE_ENDIAN; /* Unreachable; keeps compilers without noreturn happy. */
}

static mrb_value
encode_integer_parts(mrb_state *mrb, mrb_value self)
{
  mrb_value parts, width_value, order_value, output;
  uint64_t value = 0;
  uint8_t bytes[8];
  bd_writer writer;
  bd_byte_order order;
  size_t width;
  mrb_int i;

  (void)self;
  mrb_get_args(mrb, "ooo", &parts, &width_value, &order_value);
  if (!mrb_array_p(parts)) {
    mrb_raise(mrb, E_TYPE_ERROR, "integer parts must be an Array");
  }
  if (RARRAY_LEN(parts) != 4) {
    mrb_raise(mrb, E_ARGUMENT_ERROR, "integer parts must contain four limbs");
  }
  width = get_width(mrb, width_value);
  order = get_order(mrb, order_value);
  for (i = 0; i < 4; ++i) {
    mrb_value part = mrb_ary_entry(parts, i);
    mrb_int limb;

    if (!mrb_integer_p(part)) {
      mrb_raise(mrb, E_TYPE_ERROR, "each integer limb must be an Integer");
    }
    limb = mrb_integer(part);
    if (limb < 0 || limb > 65535) {
      mrb_raise(mrb, E_RANGE_ERROR, "integer limbs must be in 0..65535");
    }
    value |= (uint64_t)limb << (i * 16);
  }

  bd_writer_init(&writer, bytes, width);
  if (bd_write_uint(&writer, width, order, value) != BD_OK) {
    mrb_raise(mrb, E_RANGE_ERROR, "integer value does not fit the field width");
  }
  output = mrb_str_new(mrb, (const char *)bytes, (mrb_int)width);
  /* String#b is the public API across mruby 3.4 and 4.1; encoding flags changed. */
  return mrb_funcall(mrb, output, "b", 0);
}

static mrb_value
decode_integer_parts(mrb_state *mrb, mrb_value self)
{
  mrb_value bytes, width_value, order_value, parts;
  uint64_t value;
  bd_reader reader;
  bd_byte_order order;
  size_t width;
  int i;

  (void)self;
  mrb_get_args(mrb, "ooo", &bytes, &width_value, &order_value);
  if (!mrb_string_p(bytes)) {
    mrb_raise(mrb, E_TYPE_ERROR, "integer bytes must be a String");
  }
  width = get_width(mrb, width_value);
  order = get_order(mrb, order_value);
  if (RSTRING_LEN(bytes) != (mrb_int)width) {
    mrb_raise(mrb, E_ARGUMENT_ERROR, "integer byte count must equal the field width");
  }

  bd_reader_init(&reader, RSTRING_PTR(bytes), width);
  if (bd_read_uint(&reader, width, order, &value) != BD_OK) {
    mrb_raise(mrb, E_ARGUMENT_ERROR, "invalid integer bytes");
  }
  parts = mrb_ary_new_capa(mrb, 4);
  for (i = 0; i < 4; ++i) {
    mrb_ary_push(mrb, parts, mrb_fixnum_value((mrb_int)((value >> (i * 16)) & UINT64_C(65535))));
  }
  return parts;
}

void
mrb_mruby_bindata_gem_init(mrb_state *mrb)
{
  struct RClass *bindata = mrb_define_module(mrb, "BinData");
  struct RClass *native = mrb_define_module_under(mrb, bindata, "Native");
  mrb_define_module_function(mrb, native, "encode_integer_parts", encode_integer_parts, MRB_ARGS_REQ(3));
  mrb_define_module_function(mrb, native, "decode_integer_parts", decode_integer_parts, MRB_ARGS_REQ(3));
}

void
mrb_mruby_bindata_gem_final(mrb_state *mrb)
{
  (void)mrb;
}
