# Run with an mruby build containing this gem, or:
#   ruby -Ilib examples/packet.rb
require "bindata" unless Object.const_defined?(:BinData)

module PacketExample
  # Illustrative archive-entry format, independent of any real protocol.
  class Entry < BinData::Record
    endian :little
    uint16 :version
    uint32 :entry_id
    uint16 :category
    uint32 :timestamp
    uint16 :label_len, value: -> { label.bytesize }
    string :label, read_length: :label_len
  end

  class Packet < BinData::Record
    endian :little
    uint16 :kind
    uint32 :payload_len, value: -> { payload.bytesize }
    string :payload, read_length: :payload_len
  end
end

entry = PacketExample::Entry.new(
  version: 1, entry_id: 0x11223344, category: 7,
  timestamp: 0x01020304, label: "Example entry"
)
packet = PacketExample::Packet.new(kind: 1, payload: entry.to_binary_s)
wire = packet.to_binary_s
decoded_packet = PacketExample::Packet.read_exact(wire)
decoded_entry = PacketExample::Entry.read_exact(decoded_packet.payload)

raise "packet round trip failed" unless decoded_packet.kind == 1
raise "entry round trip failed" unless decoded_entry.snapshot == entry.snapshot

print "Packet bytes: #{wire.bytesize}\n"
print "Kind: #{decoded_packet.kind}\n"
print "Entry ID: #{decoded_entry.entry_id}\n"
print "Label: #{decoded_entry.label}\n"
