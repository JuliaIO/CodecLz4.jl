using TranscodingStreams: TranscodingStream, Error, Memory
using TestsForCodecPackages: test_roundtrip_fileio, test_roundtrip_transcode, test_roundtrip_seekstart,
    test_roundtrip_read, test_roundtrip_write, test_roundtrip_lines
using TranscodingStreams

text = b"""
Lorem ipsum dolor sit amet, consectetur adipiscing elit. Aenean sollicitudin
mauris non nisi consectetur, a dapibus urna pretium. Vestibulum non posuere
erat. Donec luctus a turpis eget aliquet. Cras tristique iaculis ex, eu
malesuada sem interdum sed. Vestibulum ante ipsum primis in faucibus orci luctus
et ultrices posuere cubilia Curae; Etiam volutpat, risus nec gravida ultricies,
erat ex bibendum ipsum, sed varius ipsum ipsum vitae dui.
"""

@testset "Transcoding" begin
    @test LZ4FrameCompressorStream <: TranscodingStream
    @test LZ4FrameDecompressorStream <: TranscodingStream

    compressed = transcode(LZ4FrameCompressor, text)
    @test sizeof(compressed) < sizeof(text)

    decompressed = transcode(LZ4FrameDecompressor, compressed)
    @test sizeof(decompressed) > sizeof(compressed)
    @test decompressed == Vector{UInt8}(text)

    test_roundtrip_read(LZ4FrameCompressorStream, LZ4FrameDecompressorStream)
    test_roundtrip_write(LZ4FrameCompressorStream, LZ4FrameDecompressorStream)
    test_roundtrip_lines(LZ4FrameCompressorStream, LZ4FrameDecompressorStream)
    test_roundtrip_seekstart(LZ4FrameCompressorStream, LZ4FrameDecompressorStream)
    test_roundtrip_fileio(LZ4FrameCompressor, LZ4FrameDecompressor)
    test_roundtrip_transcode(LZ4FrameCompressor, LZ4FrameDecompressor)

    file = IOBuffer(text)
    stream = LZ4FrameDecompressorStream(LZ4FrameCompressorStream(file))
    flush(stream)

    @test hash(read(stream)) == hash(text)
    close(stream)
    close(file)

    file = IOBuffer(text)
    stream = LZ4FrameDecompressorStream(LZ4FrameCompressorStream(file; blocksizeid = max64KB))
    flush(stream)

    @test hash(read(stream)) == hash(text)
    close(stream)
    close(file)


    file = IOBuffer("")
    stream = LZ4FrameDecompressorStream(LZ4FrameCompressorStream(file))
    flush(stream)

    @test hash(read(stream)) == hash(b"")
    close(stream)
    close(file)
end

@testset "Restarting a frame decoder" begin
    data = UInt8[mod(i * 37, 256) for i in 1:100_000]
    compressed = transcode(LZ4FrameCompressor, data)
    stream = LZ4FrameDecompressorStream(IOBuffer(compressed))
    try
        for n in (0, 1, 2, 7, 20, 1024, 60_000)
            @test read(stream, n) == data[1:n]
            seekstart(stream)
        end
        @test read(stream) == data
        seekstart(stream)
        @test read(stream) == data
    finally
        close(stream)
    end
end

@testset "Frame decoder ends" begin
    data = UInt8[mod(i * 37, 256) for i in 1:100_000]
    frame = transcode(LZ4FrameCompressor(; contentchecksum = true, blockchecksum = true), data)

    # Input with only skippable frames has no data.
    skippable = [reinterpret(UInt8, [htol(UInt32(0x184D2A50)), htol(UInt32(5))]); b"hello"]
    @test transcode(LZ4FrameDecompressor, skippable) == UInt8[]
    stream = LZ4FrameDecompressorStream(IOBuffer(skippable))
    @test read(stream) == UInt8[]
    close(stream)
    # Cutting a skippable frame short is an error too, as with the `lz4` CLI:
    # in its magic number, in its size, or in its data.
    for n in (1, 4, 6, 8, 12), input in (skippable[1:n], [frame; skippable[1:n]])
        @test_throws CodecLz4.LZ4Exception transcode(LZ4FrameDecompressor, input)
    end

    # Input that ends before the end of a frame is an error, wherever it is cut:
    # before the frame (empty input, as in ChunkCodecLibLz4), in the header, in a
    # block, before the end mark, or before the checksum.
    for n in (0, 1, 4, 6, 7, 100, length(frame) ÷ 2, length(frame) - 8, length(frame) - 4, length(frame) - 1)
        truncated = frame[1:n]
        @test_throws CodecLz4.LZ4Exception transcode(LZ4FrameDecompressor, truncated)
        stream = LZ4FrameDecompressorStream(IOBuffer(truncated))
        @test_throws CodecLz4.LZ4Exception read(stream)
        close(stream)
    end
    err = try
        transcode(LZ4FrameDecompressor, frame[1:end-1])
    catch e
        e
    end
    @test sprint(showerror, err) == "LZ4F_decompress: input ended before the end of a frame"

    # Concatenated frames, with a skippable frame between them.
    other = transcode(LZ4FrameCompressor, b"second frame")
    concatenated = [frame; skippable; other]
    expected = [data; b"second frame"]
    @test transcode(LZ4FrameDecompressor, concatenated) == expected
    for bufsize in (1, 16, 1024, 70_000)
        stream = LZ4FrameDecompressorStream(IOBuffer(concatenated); bufsize)
        @test read(stream) == expected
        close(stream)

        buf = IOBuffer()
        stream = LZ4FrameDecompressorStream(buf; bufsize)
        for chunk in Iterators.partition(concatenated, 1000)
            write(stream, chunk)
        end
        write(stream, TranscodingStreams.TOKEN_END)
        flush(stream)
        @test take!(buf) == expected
        close(stream)
    end
    # Truncating the last frame is still an error.
    @test_throws CodecLz4.LZ4Exception transcode(LZ4FrameDecompressor, concatenated[1:end-1])

    # `stop_on_end` stops after the first frame.
    stream = LZ4FrameDecompressorStream(IOBuffer(concatenated); stop_on_end = true)
    @test read(stream) == data
    @test eof(stream)
    close(stream)
end

@testset "Frame decoder context ownership" begin
    codec = LZ4FrameDecompressor()
    @test codec.dctx == C_NULL
    try
        input = UInt8[0x00]
        output = zeros(UInt8, 16)
        GC.@preserve input output begin
            # `process` before `startproc` is an error.
            @test_throws ErrorException TranscodingStreams.process(codec,
                Memory(pointer(input), 1), Memory(pointer(output), 16), Error())
        end

        # The context is created by the first `startproc`, and reused after.
        @test TranscodingStreams.startproc(codec, :read, Error()) == :ok
        context = codec.dctx
        @test context != C_NULL
        corrupted = fill(0xff, 32)
        output = zeros(UInt8, 1280)
        err = Error()
        GC.@preserve corrupted output begin
            @test TranscodingStreams.process(codec,
                Memory(pointer(corrupted), length(corrupted)),
                Memory(pointer(output), length(output)), err) == (0, 0, :error)
        end
        @test sprint(showerror, err[]) == "LZ4F_decompress: ERROR_frameType_unknown"
        @test codec.dctx == context
        @test TranscodingStreams.startproc(codec, :read, Error()) == :ok
        @test transcode(codec, transcode(LZ4FrameCompressor, text)) == text
        @test codec.dctx == context
    finally
        TranscodingStreams.finalize(codec)
    end
    @test codec.dctx == C_NULL
    @test_nowarn TranscodingStreams.finalize(codec)
end

@testset "Errors" begin
    input_data = Vector{UInt8}(text)
    output_data = Vector{UInt8}(undef, 1280)
    GC.@preserve input_data output_data begin
        input = Memory(pointer(input_data), length(input_data))
        output = Memory(pointer(output_data), length(output_data))
        # `process` before `startproc` is an error.
        not_started = LZ4FrameCompressor()
        @test not_started.ctx == C_NULL
        @test_throws ErrorException TranscodingStreams.process(not_started, input, output, Error())
        @test TranscodingStreams.startproc(not_started, :read, Error()) == :ok
        @test not_started.ctx != C_NULL
        # So is an output smaller than `minoutsize`.
        @test length(output) < TranscodingStreams.minoutsize(not_started, input)
        @test_throws ErrorException("output is smaller than `minoutsize`") TranscodingStreams.process(not_started, input, output, Error())
        TranscodingStreams.finalize(not_started)
        @test not_started.ctx == C_NULL
        @test_nowarn TranscodingStreams.finalize(not_started)

        compressed = transcode(LZ4FrameCompressor, Vector{UInt8}(text))
        corrupted = copy(compressed)
        corrupted[1] = 0x00
        file = IOBuffer(corrupted)
        stream = LZ4FrameDecompressorStream(file)
        @test_throws CodecLz4.LZ4Exception read(stream)
        @test_throws ArgumentError read(stream)

    end

    codec = LZ4FrameDecompressor()
    @test_throws CodecLz4.LZ4Exception transcode(codec, "not properly formatted")
    @test_nowarn TranscodingStreams.finalize(codec)
end

@testset "keywords" begin
    for option in (BlockSizeID, BlockMode, FrameType)
        for value in instances(option)
            @test option(Cuint(value)) == value
        end
        @test_throws ArgumentError option(typemax(Cuint))
    end

    compressor = LZ4FrameCompressor(
        blocksizeid = max64KB,
        blockmode = block_independent,
        contentchecksum = true,
        blockchecksum = true,
        frametype = skippable_frame,
        contentsize = 100,
        compressionlevel=5,
        autoflush = true
        )

    prefs = compressor.prefs[]
    @test prefs.compressionLevel == Cint(5)
    @test prefs.autoFlush == Cuint(1)
    @test prefs.reserved == (Cuint(0), Cuint(0), Cuint(0), Cuint(0))

    frame = prefs.frameInfo
    @test frame.blockSizeID == Cuint(4)
    @test frame.blockMode == Cuint(1)
    @test frame.contentChecksumFlag == Cuint(1)
    @test frame.frameType == Cuint(1)
    @test frame.contentSize == Culonglong(100)
    @test frame.blockChecksumFlag == Cuint(1)
end

# Drive `process` directly, giving each call exactly `minoutsize` bytes of output,
# with the input split into chunks of `chunksize` bytes.
function compress_with_min_outputs(codec, data, chunksize)
    out = UInt8[]
    @test TranscodingStreams.startproc(codec, :write, Error()) == :ok
    chunks = [collect(chunk) for chunk in Iterators.partition(data, chunksize)]
    push!(chunks, UInt8[])  # empty input ends the frame
    for chunk in chunks
        buf = Vector{UInt8}(undef, 0)
        Δin, Δout, code = GC.@preserve chunk buf begin
            input = Memory(pointer(chunk), length(chunk))
            resize!(buf, TranscodingStreams.minoutsize(codec, input))
            err = Error()
            result = TranscodingStreams.process(codec, input, Memory(pointer(buf), length(buf)), err)
            result[3] == :error && throw(err[])
            result
        end
        @test Δin == length(chunk)
        @test code == (isempty(chunk) ? :end : :ok)
        append!(out, view(buf, 1:Δout))
    end
    out
end

@testset "Output of exactly minoutsize" begin
    data = UInt8[mod(i * 37, 256) for i in 1:300_000]
    for kwargs in (
            (;),
            (; autoflush = true),
            # The end of the frame is just the end mark and checksum, 8 bytes,
            # against `LZ4F_compressBound(0) == 9`.
            (; autoflush = true, contentchecksum = true, blockchecksum = true),
            (; blocksizeid = max4MB, contentchecksum = true),
        )
        codec = LZ4FrameCompressor(; kwargs...)
        try
            for chunksize in (1_000, 100_000, length(data))
                compressed = compress_with_min_outputs(codec, data, chunksize)
                @test transcode(LZ4FrameDecompressor, compressed) == data
            end
            compressed = compress_with_min_outputs(codec, UInt8[], 1)
            @test transcode(LZ4FrameDecompressor, compressed) == UInt8[]
        finally
            TranscodingStreams.finalize(codec)
        end
    end
end

@testset "expectedsize is the largest output" begin
    # Random data doesn't compress, so it's close to the worst case.
    for kwargs in ((;), (; autoflush = true), (; contentchecksum = true, blockchecksum = true))
        codec = LZ4FrameCompressor(; kwargs...)
        try
            for n in (0, 1, 100, 65535, 65536, 65537, 3 * 65536 + 1, 1_000_000)
                data = rand(UInt8, n)
                expected = GC.@preserve data TranscodingStreams.expectedsize(codec, Memory(pointer(data), n))
                compressed = transcode(codec, data)
                @test length(compressed) <= expected
                @test transcode(LZ4FrameDecompressor, compressed) == data
            end
        finally
            TranscodingStreams.finalize(codec)
        end
    end
end

@testset "Small stream buffers" begin
    # The header must not take the room `LZ4F_compressUpdate` needs.
    data = UInt8[mod(i * 37, 256) for i in 1:300_000]
    for input in (b"", b"x", text, data)
        stream = LZ4FrameCompressorStream(IOBuffer(input); bufsize = 16, autoflush = true)
        compressed = read(stream)
        close(stream)
        @test transcode(LZ4FrameDecompressor, compressed) == input

        buf = IOBuffer()
        stream = LZ4FrameCompressorStream(buf; bufsize = 16, autoflush = true)
        for chunk in Iterators.partition(input, 777)
            write(stream, chunk)
        end
        write(stream, TranscodingStreams.TOKEN_END)
        flush(stream)
        @test transcode(LZ4FrameDecompressor, take!(buf)) == input
        close(stream)
    end
end

@testset "dst size fix" begin
    teststring = rand(UInt8, 800000)
    io = IOBuffer(teststring)
    stream = LZ4FrameCompressorStream(io)
    result = read(stream)
    @test_nowarn close(stream)
    close(io)

    io = IOBuffer(result)
    stream = LZ4FrameDecompressorStream(io)
    result = read(stream)
    @test result == teststring
    @test_nowarn close(stream)
    close(io)
end
