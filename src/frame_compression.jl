using TranscodingStreams: splitkwargs

const BUF_SIZE = 16*1024
const LZ4_FOOTER_SIZE = 4

mutable struct LZ4FrameCompressor <: TranscodingStreams.Codec
    ctx::Ptr{LZ4F_cctx}
    prefs::Base.RefValue{LZ4F_preferences_t}
    header::Vector{UInt8}
    write_header::Bool
end

"""
    LZ4FrameCompressor(; kwargs...)

Create an LZ4 frame compression codec.

The output is the standard LZ4 frame format, readable by the `lz4` command line
tool and [`LZ4FrameDecompressor`](@ref).

# Keywords
- `blocksizeid::BlockSizeID=default_size`: `max64KB`, `max256KB`, `max1MB`, `max4MB`, or `default_size`
- `blockmode::BlockMode=block_linked`: `block_linked` or `block_independent`
- `contentchecksum::Bool=false`: if `true`, frame is terminated with a
    32-bit checksum of decompressed data
- `frametype::FrameType=normal_frame`: `normal_frame` or `skippable_frame`
- `contentsize::Integer=0`: size of uncompressed content (0 for unknown)
- `blockchecksum::Bool=false`: if `true`, each block is followed by a
    checksum of the block's compressed data
- `compressionlevel::Integer=0`: compression level (-1..12)
- `autoflush::Bool=false`: always flush if `true`
"""
function LZ4FrameCompressor(; kwargs...)
    x, y = splitkwargs(kwargs, (:compressionlevel, :autoflush))
    ctx = Ptr{LZ4F_cctx}(C_NULL)
    frame = LZ4F_frameInfo_t(; y...)
    prefs = Ref(LZ4F_preferences_t(frame; x...))
    return LZ4FrameCompressor(ctx, prefs, Vector{UInt8}(undef, LZ4F_HEADER_SIZE_MAX), false)
end

const LZ4FrameCompressorStream{S} = TranscodingStream{LZ4FrameCompressor,S} where S<:IO

"""
    LZ4FrameCompressorStream(stream::IO; kwargs...)

Create an LZ4 frame compression stream that writes compressed data to, or reads
uncompressed data from, `stream`.
Keywords are passed to [`LZ4FrameCompressor`](@ref) or `TranscodingStream`.
"""
function LZ4FrameCompressorStream(stream::IO; kwargs...)
    x, y = splitkwargs(kwargs, (:blocksizeid, :blockmode, :contentchecksum, :blockchecksum, :frametype, :contentsize, :compressionlevel, :autoflush))
    return TranscodingStream(LZ4FrameCompressor(; x...), stream; y...)
end

function TranscodingStreams.expectedsize(codec::LZ4FrameCompressor, input::Memory)::Int
    LZ4F_compressBound(length(input), codec.prefs) + LZ4F_HEADER_SIZE_MAX + LZ4_FOOTER_SIZE
end

function TranscodingStreams.minoutsize(codec::LZ4FrameCompressor, input::Memory)::Int
    LZ4F_compressBound(length(input), codec.prefs)
end

function TranscodingStreams.initialize(codec::LZ4FrameCompressor)::Nothing
    cctxPtr = Ref{Ptr{LZ4F_cctx}}(C_NULL)
    LZ4F_createCompressionContext(cctxPtr, LZ4F_getVersion())
    codec.ctx = cctxPtr[]
    nothing
end

function TranscodingStreams.finalize(codec::LZ4FrameCompressor)::Nothing
    LZ4F_freeCompressionContext(codec.ctx)
    codec.ctx = C_NULL
    nothing
end

function TranscodingStreams.startproc(codec::LZ4FrameCompressor, mode::Symbol, error::Error)::Symbol
    try
        header = codec.header
        resize!(header, LZ4F_HEADER_SIZE_MAX)
        headerSize = LZ4F_compressBegin(codec.ctx, header, convert(Csize_t, sizeof(header)), codec.prefs)
        resize!(header, headerSize)
        codec.write_header = true
        :ok
    catch err
        error[] = err
        :error
    end
end

function TranscodingStreams.process(codec::LZ4FrameCompressor, input::Memory, output::Memory, error::Error)::Tuple{Int,Int,Symbol}
    data_read = 0
    data_written = 0
    if codec.write_header
        if length(output) < sizeof(codec.header)
            error[] = ErrorException("Output buffer too small for header.")
            return (data_read, data_written, :error)
        end
        data_written = sizeof(codec.header)
        GC.@preserve codec unsafe_copyto!(output.ptr, pointer(codec.header), data_written)
        codec.write_header = false
    end

    data_read = length(input)
    try
        if data_read == 0
            data_written += LZ4F_compressEnd(codec.ctx, output.ptr + data_written, length(output) - data_written, C_NULL)
            (data_read, data_written, :end)
        else
            data_written += LZ4F_compressUpdate(codec.ctx, output.ptr + data_written, length(output) - data_written, input.ptr, data_read, C_NULL)
            (data_read, data_written, :ok)
        end

    catch err
        error[] = err
        data_read = 0
        (data_read, data_written, :error)
    end

end

mutable struct LZ4FrameDecompressor <: TranscodingStreams.Codec
    dctx::Ptr{LZ4F_dctx}
end

"""
    LZ4FrameDecompressor()

Create an LZ4 frame decompression codec.

Reads the standard LZ4 frame format, including data written by the `lz4` command
line tool and [`LZ4FrameCompressor`](@ref). Concatenated frames are decompressed
one after another.
"""
function LZ4FrameDecompressor()
    dctx = Ptr{LZ4F_dctx}(C_NULL)
    return LZ4FrameDecompressor(dctx)
end

const LZ4FrameDecompressorStream{S} = TranscodingStream{LZ4FrameDecompressor,S} where S<:IO

"""
    LZ4FrameDecompressorStream(stream::IO; kwargs...)

Create an LZ4 frame decompression stream that reads compressed data from, or writes
decompressed data to, `stream`. Keywords are passed to `TranscodingStream`.
"""
function LZ4FrameDecompressorStream(stream::IO; kwargs...)
    return TranscodingStream(LZ4FrameDecompressor(), stream; kwargs...)
end

function TranscodingStreams.initialize(codec::LZ4FrameDecompressor)::Nothing
    dctxPtr = Ref{Ptr{LZ4F_dctx}}(C_NULL)
    LZ4F_createDecompressionContext(dctxPtr, LZ4F_getVersion())
    codec.dctx = dctxPtr[]
    nothing
end

function TranscodingStreams.finalize(codec::LZ4FrameDecompressor)::Nothing
    LZ4F_freeDecompressionContext(codec.dctx)
    codec.dctx = C_NULL
    nothing
end

function TranscodingStreams.startproc(codec::LZ4FrameDecompressor, mode::Symbol, error::Error)::Symbol
    try
        LZ4F_resetDecompressionContext(codec.dctx)
        :ok
    catch err
        error[] = err
        :error
    end
end

function TranscodingStreams.process(codec::LZ4FrameDecompressor, input::Memory, output::Memory, error::Error)::Tuple{Int,Int,Symbol}
    data_read = 0
    data_written = 0

    try
        if length(input) == 0
            (data_read, data_written, :end)
        else
            src_size = Ref{Csize_t}(length(input))
            dst_size = Ref{Csize_t}(length(output))
            LZ4F_decompress(codec.dctx, output.ptr, dst_size, input.ptr, src_size, C_NULL)
            (src_size[], dst_size[], :ok)
        end
    catch err
        error[] = err
        (data_read, data_written, :error)
    end

end
