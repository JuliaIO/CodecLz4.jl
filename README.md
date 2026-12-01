# CodecLz4

[![Stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://juliaio.github.io/CodecLz4.jl/stable)
[![Latest](https://img.shields.io/badge/docs-latest-blue.svg)](https://juliaio.github.io/CodecLz4.jl/latest)
[![Build Status](https://github.com/JuliaIO/CodecLz4.jl/actions/workflows/CI.yml/badge.svg?branch=master)](https://github.com/JuliaIO/CodecLz4.jl/actions/workflows/CI.yml)
[![CodeCov](https://codecov.io/gh/JuliaIO/CodecLz4.jl/branch/master/graph/badge.svg)](https://codecov.io/gh/JuliaIO/CodecLz4.jl)

Provides transcoding codecs for compression and decompression with LZ4. Source: [LZ4](https://github.com/lz4/lz4)
The compression algorithm is similar to the compression available through [Blosc.jl](https://github.com/stevengj/Blosc.jl), but uses the LZ4 Frame format.

For non-streaming use, where the whole input is already in memory, consider
[ChunkCodecLibLz4](https://github.com/JuliaIO/ChunkCodecs.jl/tree/main/LibLz4) instead.
It is designed for compressing and decompressing whole arrays in the LZ4 frame and block formats.

Non-streaming functions for single raw LZ4 blocks are also included here via `lz4_compress`, `lz4_hc_compress`, and `lz4_decompress`.

A raw LZ4 block is not the LZ4 frame format, so these functions cannot read or write `.lz4` files or data from
`LZ4FrameCompressor`, and vice versa.

> [!WARNING]
> Do not use `LZ4FastCompressor`, `LZ4HCCompressor`, or `LZ4SafeDecompressor` for new data.
> They write a block-stream format that is specific to CodecLz4 and depends on the byte order
> of the machine that wrote it, so no other LZ4 tool can read it.
> They are only kept to read existing data. Use `LZ4FrameCompressor` and `LZ4FrameDecompressor` instead.

## Installation

```julia
Pkg.add("CodecLz4")
```

## Usage

```julia
using CodecLz4

# Some text.
text = """
Lorem ipsum dolor sit amet, consectetur adipiscing elit. Aenean sollicitudin
mauris non nisi consectetur, a dapibus urna pretium. Vestibulum non posuere
erat. Donec luctus a turpis eget aliquet. Cras tristique iaculis ex, eu
malesuada sem interdum sed. Vestibulum ante ipsum primis in faucibus orci luctus
et ultrices posuere cubilia Curae; Etiam volutpat, risus nec gravida ultricies,
erat ex bibendum ipsum, sed varius ipsum ipsum vitae dui.
"""

# Streaming API.
stream = LZ4FrameCompressorStream(IOBuffer(text))
for line in eachline(LZ4FrameDecompressorStream(stream))
println(line)
end
close(stream)

# Array API.
compressed = transcode(LZ4FrameCompressor, text)
@assert sizeof(compressed) < sizeof(text)
@assert transcode(LZ4FrameDecompressor, compressed) == Vector{UInt8}(text)
```
The API is heavily based off of [CodecZLib](https://github.com/JuliaIO/CodecZlib.jl), and uses [TranscodingStreams.jl](https://github.com/JuliaIO/TranscodingStreams.jl). See those for details.
