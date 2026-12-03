using TranscodingStreams: splitkwargs

const BUF_SIZE = 16*1024

mutable struct LZ4FrameCompressor <: TranscodingStreams.Codec
    ctx::Ptr{LZ4F_cctx}
    prefs::Base.RefValue{LZ4F_preferences_t}
    # Whether `process` has started the current frame with `LZ4F_compressBegin`.
    begun::Bool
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
- `frametype::FrameType=normal_frame`: ignored. LZ4 always writes a normal
    frame; this field is only filled in when reading a frame. `skippable_frame`
    does not make a skippable frame.
- `contentsize::Integer=0`: size of uncompressed content (0 for unknown)
- `blockchecksum::Bool=false`: if `true`, each block is followed by a
    checksum of the block's compressed data
- `compressionlevel::Integer=0`: compression level. Levels from `2` to `12` use
    LZ4 HC, which is slower and gives a better ratio as the level goes up;
    values above `12` act as `12`. Lower levels use the fast compressor: `0`
    (the default) and `1` are the same, and negative values are faster still,
    with a worse ratio the more negative they are.
- `autoflush::Bool=false`: always flush if `true`
"""
function LZ4FrameCompressor(; kwargs...)
    x, y = splitkwargs(kwargs, (:compressionlevel, :autoflush))
    ctx = Ptr{LZ4F_cctx}(C_NULL)
    frame = LZ4F_frameInfo_t(; y...)
    prefs = Ref(LZ4F_preferences_t(frame; x...))
    return LZ4FrameCompressor(ctx, prefs, false)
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

# The most output a whole frame of `input` can take: the frame header, plus the
# worst case for compressing `input` and ending the frame. `LZ4F_compressBound`
# already includes the frame footer.
function TranscodingStreams.expectedsize(codec::LZ4FrameCompressor, input::Memory)::Int
    LZ4F_compressBound(length(input), codec.prefs) + LZ4F_HEADER_SIZE_MAX
end

# Room for the frame header, plus the worst case for compressing all of `input`,
# or for ending the frame if `input` is empty. TranscodingStreams provides at
# least this much output to every call to `process`, so `process` never has to
# split its work across calls.
function TranscodingStreams.minoutsize(codec::LZ4FrameCompressor, input::Memory)::Int
    LZ4F_compressBound(length(input), codec.prefs) + LZ4F_HEADER_SIZE_MAX
end

function TranscodingStreams.finalize(codec::LZ4FrameCompressor)::Nothing
    LZ4F_freeCompressionContext(codec.ctx)
    codec.ctx = C_NULL
    nothing
end

function TranscodingStreams.startproc(codec::LZ4FrameCompressor, mode::Symbol, error::Error)::Symbol
    try
        # Like CodecZstd, create the context on first use instead of in `initialize`.
        if codec.ctx == C_NULL
            cctxPtr = Ref{Ptr{LZ4F_cctx}}(C_NULL)
            LZ4F_createCompressionContext(cctxPtr, LZ4F_VERSION)
            codec.ctx = cctxPtr[]
        end
        codec.begun = false
        :ok
    catch err
        error[] = err
        :error
    end
end

function TranscodingStreams.process(codec::LZ4FrameCompressor, input::Memory, output::Memory, error::Error)::Tuple{Int,Int,Symbol}
    if codec.ctx == C_NULL
        Base.error("`startproc` must be called before `process`")
    end
    if length(output) < TranscodingStreams.minoutsize(codec, input)
        Base.error("output is smaller than `minoutsize`")
    end
    data_written = 0
    try
        if !codec.begun
            # This also abandons any unfinished frame, so the context can be
            # reused after an error.
            data_written += LZ4F_compressBegin(codec.ctx, output.ptr, length(output), codec.prefs)
            codec.begun = true
        end
        dst = output.ptr + data_written
        capacity = length(output) - data_written
        if length(input) == 0
            # Since LZ4 v1.11, `LZ4F_compressEnd` may write only part of the end
            # of the frame, but not with `LZ4F_compressBound(0)` bytes of room.
            data_written += LZ4F_compressEnd(codec.ctx, dst, capacity, C_NULL)
            (0, data_written, :end)
        else
            data_written += LZ4F_compressUpdate(codec.ctx, dst, capacity, input.ptr, length(input), C_NULL)
            (length(input), data_written, :ok)
        end
    catch err
        error[] = err
        (0, data_written, :error)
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
one after another, and skippable frames are skipped. Input that is empty, or
ends partway through a frame, is an error.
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

function TranscodingStreams.finalize(codec::LZ4FrameDecompressor)::Nothing
    LZ4F_freeDecompressionContext(codec.dctx)
    codec.dctx = C_NULL
    nothing
end

function TranscodingStreams.startproc(codec::LZ4FrameDecompressor, mode::Symbol, error::Error)::Symbol
    try
        if codec.dctx == C_NULL
            dctxPtr = Ref{Ptr{LZ4F_dctx}}(C_NULL)
            LZ4F_createDecompressionContext(dctxPtr, LZ4F_VERSION)
            codec.dctx = dctxPtr[]
        else
            LZ4F_resetDecompressionContext(codec.dctx)
        end
        :ok
    catch err
        error[] = err
        :error
    end
end

function TranscodingStreams.process(codec::LZ4FrameDecompressor, input::Memory, output::Memory, error::Error)::Tuple{Int,Int,Symbol}
    if codec.dctx == C_NULL
        Base.error("`startproc` must be called before `process`")
    end
    try
        # Empty input means the input has ended. TranscodingStreams doesn't call
        # `process` again after `:end` unless more input follows, so either no
        # frame has started or the current one is unfinished. Either way, first
        # let `LZ4F_decompress` write out any decoded data that didn't fit in the
        # output last time.
        src_size = Ref{Csize_t}(length(input))
        dst_size = Ref{Csize_t}(length(output))
        hint = LZ4F_decompress(codec.dctx, output.ptr, dst_size, input.ptr, src_size, C_NULL)
        data_read = Int(src_size[])
        data_written = Int(dst_size[])
        # `LZ4F_decompress` returns 0 once a frame is fully decoded. Returning
        # `:end` then lets TranscodingStreams restart for any following frame.
        if hint == 0
            (data_read, data_written, :end)
        elseif length(input) == 0 && data_written == 0
            error[] = LZ4Exception("LZ4F_decompress", "input ended before the end of a frame")
            (data_read, data_written, :error)
        else
            (data_read, data_written, :ok)
        end
    catch err
        error[] = err
        (0, 0, :error)
    end
end
