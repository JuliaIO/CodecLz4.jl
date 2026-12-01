# CodecLz4.jl

LZ4 compression and decompression codecs for
[TranscodingStreams.jl](https://github.com/JuliaIO/TranscodingStreams.jl), using
[liblz4](https://github.com/lz4/lz4).

## Frame format

The standard LZ4 frame format, compatible with the `lz4` command line tool.

```@docs
LZ4FrameCompressor
LZ4FrameCompressorStream
LZ4FrameDecompressor
LZ4FrameDecompressorStream
```

## Block format

Single LZ4 blocks, compatible with other LZ4 block implementations.

!!! note
    The block format is not the frame format. These functions cannot read
    `.lz4` files or the output of [`LZ4FrameCompressor`](@ref), and their output
    cannot be read by [`LZ4FrameDecompressor`](@ref) or the `lz4` command line tool.

```@docs
lz4_compress
lz4_hc_compress
lz4_decompress
```

## Block-stream codecs (not recommended)

!!! warning
    Do not use these codecs for new data. They write a format specific to
    CodecLz4: a sequence of LZ4 blocks, each prefixed with its compressed size in
    the byte order of the machine that wrote it. No other LZ4 tool can read it.
    Use the [Frame format](@ref) codecs instead. These codecs are only kept
    to read existing data.

```@docs
LZ4FastCompressor
LZ4FastCompressorStream
LZ4HCCompressor
LZ4HCCompressorStream
LZ4SafeDecompressor
LZ4SafeDecompressorStream
```
