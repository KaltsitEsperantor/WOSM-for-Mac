#!/usr/bin/env python3
"""Generates binary import fixtures (OSM PBF, ESRI Shapefile + DBF + PRJ) for the unit tests.

Usage: python3 scripts/gen_test_fixtures.py
Writes files into Tests/WOSMCoreTests/Fixtures/.
"""
import os
import struct
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIXTURES = os.path.join(ROOT, "Tests", "WOSMCoreTests", "Fixtures")


# ---------------------------------------------------------------- protobuf helpers

def varint(value):
    out = bytearray()
    value &= (1 << 64) - 1
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def zigzag(value):
    return (value << 1) ^ (value >> 63)


def field_varint(number, value):
    return varint((number << 3) | 0) + varint(value)


def field_bytes(number, payload):
    return varint((number << 3) | 2) + varint(len(payload)) + payload


def packed(values):
    return b"".join(varint(v) for v in values)


def packed_zigzag(values):
    return packed([zigzag(v) for v in values])


# ---------------------------------------------------------------- PBF fixture

def build_pbf():
    strings = ["", "name", "Gate", "highway", "residential", "amenity", "cafe", "Brandenburger Tor"]
    stringtable = b"".join(field_bytes(1, s.encode("utf-8")) for s in strings)

    # Raw coordinates use granularity 100 (1e-7 degrees per unit).
    def raw(deg):
        return int(round(deg * 1e7))

    node_lat = [raw(52.0), raw(52.0), raw(52.01), raw(52.05)]
    node_lon = [raw(13.0), raw(13.01), raw(13.01), raw(13.05)]

    def deltas(values):
        out = []
        previous = 0
        for v in values:
            out.append(v - previous)
            previous = v
        return out

    ids = [1, 2, 3, 4]
    # Node 4 carries tags: amenity=cafe (indices 5, 6) and name=Brandenburger Tor (1, 7).
    keys_vals = [0, 0, 0, 5, 6, 1, 7, 0]
    dense = (
        field_bytes(1, packed_zigzag(deltas(ids)))
        + field_bytes(8, packed_zigzag(deltas(node_lat)))
        + field_bytes(9, packed_zigzag(deltas(node_lon)))
        + field_bytes(10, packed(keys_vals))
    )
    way = (
        field_varint(1, 10)  # id
        + field_bytes(2, packed([3]))  # keys -> "highway"
        + field_bytes(3, packed([4]))  # vals -> "residential"
        + field_bytes(8, packed_zigzag(deltas([1, 2, 3])))  # refs
    )
    group = field_bytes(2, dense) + field_bytes(3, way)
    block = stringtable + field_bytes(2, group) + field_varint(17, 100)

    def make_blob(block_bytes):
        compressed = zlib.compress(block_bytes)
        return field_varint(2, len(block_bytes)) + field_bytes(3, compressed)

    def make_file_entry(blob_type, block_bytes):
        blob = make_blob(block_bytes)
        header = field_bytes(1, blob_type.encode("ascii")) + field_varint(3, len(blob))
        return struct.pack(">I", len(header)) + header + blob

    header_block = field_bytes(4, b"OsmSchema-V0.6") + field_bytes(4, b"DenseNodes")
    data = make_file_entry("OSMHeader", header_block) + make_file_entry("OSMData", block)
    with open(os.path.join(FIXTURES, "test.pbf"), "wb") as fh:
        fh.write(data)


# ---------------------------------------------------------------- Shapefile fixtures

def shape_header(shape_type, file_length_bytes, bbox):
    header = bytearray(100)
    struct.pack_into(">i", header, 0, 9994)
    struct.pack_into(">i", header, 24, file_length_bytes // 2)
    struct.pack_into("<i", header, 28, 1000)
    struct.pack_into("<i", header, 32, shape_type)
    struct.pack_into("<4d", header, 36, *bbox)
    return bytes(header)


def shape_record(record_number, content):
    return struct.pack(">ii", record_number, len(content) // 2) + content


def build_polygon_shp():
    exterior = [(0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0), (0.0, 0.0)]  # clockwise = exterior
    hole = [(0.2, 0.2), (0.8, 0.2), (0.8, 0.8), (0.2, 0.8), (0.2, 0.2)]  # counter-clockwise = hole
    points = exterior + hole
    body = struct.pack("<i4dii", 5, 0.0, 0.0, 1.0, 1.0, 2, len(points))
    body += struct.pack("<2i", 0, len(exterior))
    for x, y in points:
        body += struct.pack("<2d", x, y)
    record = shape_record(1, body)
    file_length = 100 + len(record)
    data = shape_header(5, file_length, (0.0, 0.0, 1.0, 1.0)) + record
    with open(os.path.join(FIXTURES, "poly.shp"), "wb") as fh:
        fh.write(data)
    write_dbf("poly.dbf", [("Name", "C", 20, 0), ("Count", "N", 6, 0)], [{"Name": "Test Park", "Count": "5"}])
    with open(os.path.join(FIXTURES, "poly.prj"), "w", encoding="utf-8") as fh:
        fh.write('GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]')


def build_points_shp():
    body = struct.pack("<idd", 1, 13.5, 52.5)
    record = shape_record(1, body)
    file_length = 100 + len(record)
    data = shape_header(1, file_length, (13.5, 52.5, 13.5, 52.5)) + record
    with open(os.path.join(FIXTURES, "pts.shp"), "wb") as fh:
        fh.write(data)
    write_dbf("pts.dbf", [("Name", "C", 10, 0), ("Height", "N", 8, 1)], [{"Name": "Poi", "Height": "12.5"}])


def write_dbf(name, fields, records):
    header_len = 32 + 32 * len(fields) + 1
    record_len = 1 + sum(f[2] for f in fields)
    out = bytearray()
    out += struct.pack("<BBBBIHH20x", 0x03, 126, 12, 27, len(records), header_len, record_len)
    for field_name, field_type, length, decimals in fields:
        desc = bytearray(32)
        encoded = field_name.encode("ascii")[:11]
        desc[0:len(encoded)] = encoded
        desc[11] = ord(field_type)
        desc[16] = length
        desc[17] = decimals
        out += desc
    out += b"\r"
    for record in records:
        out += b" "
        for field_name, field_type, length, decimals in fields:
            value = record.get(field_name, "")
            if field_type == "N":
                text = value.rjust(length)
            else:
                text = value.ljust(length)
            encoded = text.encode("ascii")[:length].ljust(length, b" ")
            out += encoded
    out += b"\x1a"
    with open(os.path.join(FIXTURES, name), "wb") as fh:
        fh.write(bytes(out))


def main():
    os.makedirs(FIXTURES, exist_ok=True)
    build_pbf()
    build_polygon_shp()
    build_points_shp()
    print("fixtures written to", FIXTURES)


if __name__ == "__main__":
    main()
