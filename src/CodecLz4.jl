__precompile__()
module CodecLz4

using Lz4_jll: liblz4
using TranscodingStreams
using TranscodingStreams: TranscodingStream, Memory, Error

export LZ4FrameCompressor, LZ4FrameCompressorStream,
    LZ4FrameDecompressor, LZ4FrameDecompressorStream,
    LZ4FastCompressor, LZ4FastCompressorStream,
    LZ4SafeDecompressor, LZ4SafeDecompressorStream,
    LZ4HCCompressor, LZ4HCCompressorStream,
    BlockSizeID, default_size, max64KB, max256KB, max1MB, max4MB,
    BlockMode, block_linked, block_independent,
    FrameType, normal_frame, skippable_frame,
    lz4_compress, lz4_hc_compress, lz4_decompress

struct LZ4Exception <: Exception
    src::AbstractString
    msg::AbstractString
end

Base.showerror(io::IO, ex::LZ4Exception) = print(io, "$(ex.src): $(ex.msg)")

"""
    @gcsafe_ccall lib.fn(arg::T, ...)::R

Call a C function that does not call back into Julia, allowing the GC to run
concurrently with it. Uses `@ccall gc_safe=true` on Julia 1.12 and later, and a
plain `@ccall` on older versions.
"""
macro gcsafe_ccall(expr)
    if VERSION >= v"1.12"
        esc(:(Base.@ccall gc_safe = true $expr))
    else
        esc(:(Base.@ccall $expr))
    end
end

# Shared by the docstrings of the block-stream codecs.
const BLOCK_STREAM_WARNING = """
!!! warning "Not recommended"
    Do not use the block-stream codecs for new data. Their format is specific to
    CodecLz4: no other LZ4 tool can read it, and each block's size is stored in
    the byte order of the machine that wrote it. They are only kept for existing
    data. Use [`LZ4FrameCompressor`](@ref) and [`LZ4FrameDecompressor`](@ref)
    instead, which use the standard LZ4 frame format.
"""

include("headers/lz4frame.jl")
include("headers/lz4.jl")
include("headers/lz4hc.jl")
include("frame_compression.jl")
include("hc_compression.jl")
include("lz4_compression.jl")
include("simple_compression.jl")

end
