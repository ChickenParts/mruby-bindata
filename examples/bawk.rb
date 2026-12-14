# Run with a mruby build containing this gem, or:
#   ruby -Ilib examples/bawk.rb
require "bindata" unless Object.const_defined?(:BinData)

module BAWK
  # Mirrors src/protocol/client.rb's uint32 opcode + uint32 payload byte length.
  # This is an example schema, not a transport or RPC dispatcher.
  class Frame < BinData::Record
    endian :little
    uint32 :opcode
    uint32 :data_len, value: -> { data.bytesize }
    string :data, read_length: :data_len
  end

  class ConnectRequest < BinData::Record
    endian :little
    uint32 :magic
  end

  class ConnectResponse < BinData::Record
    endian :little
    uint32 :magic
    uint32 :session_id
  end

  class CreateWindowRequest < BinData::Record
    endian :little
    uint16 :x
    uint16 :y
    uint16 :w
    uint16 :h
    uint32 :flags
    uint16 :title_len, value: -> { title.bytesize }
    # BAWK's original generator emits stringz for byte_array. That is a
    # terminator-based type. Length-delimited protocol bytes must use string.
    string :title, read_length: :title_len
  end

  class CreateWindowResponse < BinData::Record
    endian :little
    uint32 :window_id
  end

  class MRubyCommandRequest < BinData::Record
    endian :little
    uint16 :cmd_len, value: -> { cmd.bytesize }
    string :cmd, read_length: :cmd_len
  end
end

request = BAWK::CreateWindowRequest.new(
  x: 10, y: 20, w: 640, h: 480, flags: 0, title: "Hello, BAWK!"
)
frame = BAWK::Frame.new(opcode: 2, data: request.to_binary_s)
wire = frame.to_binary_s

decoded_frame = BAWK::Frame.read_exact(wire)
decoded_request = BAWK::CreateWindowRequest.read_exact(decoded_frame.data)

print "Frame bytes: #{wire.bytesize}\n"
print "Opcode: #{decoded_frame.opcode}\n"
print "Window: #{decoded_request.w} x #{decoded_request.h}\n"
print "Title: #{decoded_request.title}\n"
