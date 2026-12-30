@testset "tags" begin
    @testset "exact fit tags" begin
        tf = TiffImages.TiffFile{UInt32}()
        t1 = TiffImages.Tag(UInt16(TiffImages.IMAGEWIDTH), 0x00000200)
        @test write(tf, t1) # should fit so true

        seekstart(tf.io)
        t2 = read(tf, TiffImages.Tag)
        @test t1 == t2
    end

    @testset "small tags" begin
        tf = TiffImages.TiffFile{UInt32}()
        t1 = TiffImages.Tag(UInt16(TiffImages.COMPRESSION), 0x0001)
        @test write(tf, t1) # should fit but needs padding
        @test position(tf.io) == 12 # should be full length

        seekstart(tf.io)
        t2 = read(tf, TiffImages.Tag)
        @test t2.data == 0x0001
    end

    @testset "large tags" begin
        tf = TiffImages.TiffFile{UInt32}()
        offsets = UInt32[8, 129848, 259688, 389528]
        t1 = TiffImages.Tag(UInt16(TiffImages.STRIPOFFSETS), offsets)

        @test !write(tf, t1) # should fail to write into tf since it's too large
        @test position(tf.io) == 12

        data = Array{UInt8}(undef, 12)
        seekstart(tf.io)
        read!(tf.io, data)

        @test all(data .== 0x00)

        seekstart(tf.io)
        @test write(tf, t1, 12)

        seekstart(tf.io)
        t2 = read(tf, TiffImages.Tag)

        # make sure the data field contains our single offset from above
        @test typeof(t2) <: TiffImages.Tag{<: TiffImages.RemoteData}
        @test getfield(t2, :data).position == 12
    end

    @testset "String length equal to offset size" begin
        tf = TiffImages.TiffFile{UInt32}()
        t1 = TiffImages.Tag(TiffImages.SOFTWARE, "test")

        # should fail because it's too large to fit
        @test !write(tf, t1)
        @test position(tf.io) == 12

        t3 = TiffImages.Tag(TiffImages.SOFTWARE, "tes\0")
        seekstart(tf.io)
        @test write(tf, t3)
        @test position(tf.io) == 12

        seekstart(tf.io)
        t4 = read(tf, TiffImages.Tag)

        # Since this is a NUL-terminated string of length 4 it should fit
        @test getfield(t4, :data) == "tes\0"
        @test t4.data == "tes"
    end

    @testset "UTF-8 strings" begin
        ifd = TiffImages.IFD(UInt32)
        ifd[TiffImages.IMAGEDESCRIPTION] = "αβγ" # 2 bytes each, 6 total
        ifd[TiffImages.SOFTWARE] = "∫" # 3 byte character

        tf = TiffImages.TiffFile{UInt32}()
        write(tf, ifd)

        ifd2 = first(tf)
        TiffImages.load!(tf, ifd2)

        @test ifd[TiffImages.SOFTWARE] == ifd2[TiffImages.SOFTWARE]
        @test ifd[TiffImages.IMAGEDESCRIPTION] == ifd2[TiffImages.IMAGEDESCRIPTION] # test remote data utf-8
    end
end

@testset "ifds" begin
    tf = TiffImages.TiffFile{UInt32}()
    ifd = TiffImages.IFD(UInt32)
    ifd[TiffImages.IMAGEDESCRIPTION] = "Testing IFD read/write"
    ifd[TiffImages.IMAGEWIDTH] = UInt32(512)
    ifd[TiffImages.IMAGELENGTH] = UInt32(512)
    ifd[TiffImages.XRESOLUTION] = Rational{UInt32}(72, 1)
    ifd[TiffImages.COMPRESSION] = TiffImages.COMPRESSION_NONE
    ifd[TiffImages.SAMPLESPERPIXEL] = 1
    ifd[TiffImages.PHOTOMETRIC] = TiffImages.PHOTOMETRIC_MINISBLACK
    ifd[TiffImages.STRIPBYTECOUNTS] = UInt32[512*512]
    ifd[TiffImages.BITSPERSAMPLE] = 8
    ifd[TiffImages.ICCPROFILE] = Any[0x00, 0x00, 0x0b, 0xe8, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x6d]

    write(tf, ifd)

    seekstart(tf.io)
    read_ifd, next_ifd = read(tf, TiffImages.IFD)
    
    seekend(tf.io)
    @test sizeof(ifd) == position(tf.io) # predicted size should match actual size
    @test sizeof(read_ifd) == position(tf.io) # unloaded IFDs should also compute properly

    TiffImages.load!(tf, read_ifd)

    @test all(sort(collect(ifd), by = x -> x[1]) .== sort(collect(read_ifd), by = x -> x[1]))
end

@testset "Simple 2D image" begin
    filepath = get_example("house.tif")
    img = TiffImages.load(filepath)

    img2 = TiffImages.DenseTaggedImage(Gray{Float64}.(img.data));
    path, io = mktemp()
    write(io, img2)
    img3 = TiffImages.load(path)
    @test eltype(img3) == Gray{Float64}
end

@testset "3D image" begin
    filepath = get_example("mri.tif")
    img = TiffImages.load(filepath)

    img2 = TiffImages.DenseTaggedImage(RGB{Float64}.(img.data));
    path, io = mktemp()
    write(io, img2)
    img3 = TiffImages.load(path)
    @test eltype(img3) == RGB{Float64}
end

@testset "BigTIFF saving" begin
    filepath = get_example("house.tif")
    img = TiffImages.load(filepath)

    ifd = TiffImages._constructifd(img.data, UInt64);
    img2 = TiffImages.DenseTaggedImage(img.data, ifd)
    path, io = mktemp()
    write(io, img2)
    img3 = TiffImages.load(path)
    @test eltype(img3) == GrayA{N0f8}
end

@testset "BigTIFF container selection (#74)" begin
    samples = (
        Gray.(zeros(UInt8, 10, 10)),
        rand(RGB{N0f8}, 8, 8),
        Gray.(zeros(UInt8, 10, 10, 3)),
        rand(RGB{N0f8}, 8, 8, 2),
        Gray{Float64}.(rand(4, 5, 2)),
        rand(Gray{N4f12}, 10, 10),
        Gray{N7f1}.(rand(Bool, 16, 17)),
    )

    for data in samples
        img = TiffImages.DenseTaggedImage(data)
        path, io = mktemp()
        close(io)
        TiffImages.save(path, img)
        @test TiffImages.offset(img) == UInt32
        @test TiffImages._estimated_filesize(data, UInt32) == filesize(path)
        rm(path)
    end

    # Classic TIFF can address files up to 4 GiB; one extra byte needs BigTIFF.
    tiff_limit = UInt64(typemax(UInt32)) + 1
    @test !TiffImages._needs_bigtiff(tiff_limit)
    @test TiffImages._needs_bigtiff(tiff_limit + 1)

    # Pixel payload just below the old 4 GiB check can still overflow once
    # header and IFD bytes are included.
    data = Gray.(zeros(UInt8, 8, 8, 2))
    overhead = TiffImages._estimated_filesize(data, UInt32) - sizeof(eltype(data)) * length(data)
    @test overhead > 0
    pixel_bytes = tiff_limit - overhead + 1
    @test pixel_bytes < typemax(UInt32) # old pixel-only check would keep classic TIFF
    @test TiffImages._needs_bigtiff(pixel_bytes + overhead)
    @test !TiffImages._needs_bigtiff(tiff_limit)
end

@testset "DenseTaggedImage with OffsetArray (#46)" begin
    for T in (Gray, RGB)
        data = OffsetArray(rand(T, 10, 10), -1, -1);
        filepath = tempname()
        TiffImages.save(filepath, data)

        data_saveload = TiffImages.load(filepath)
        # the offset is stripped when saving
        @test axes(data_saveload) != axes(data)
        @test data_saveload == collect(data)
    end
end

@testset "DenseTaggedImage with AxisArray" begin
    for T in (Gray, RGB)
        data = AxisArray(rand(Gray, 100, 100, 3), :h, :w)
        filepath = tempname()
        TiffImages.save(filepath, data)

        # the axis information is stripped when saving
        data_saveload = TiffImages.load(filepath)
        @test axes(data_saveload) == axes(data)
        @test data_saveload == collect(data)
    end
end

@testset "save function" begin
    data = rand(RGB{N0f8}, 128, 128)
    filepath = tempname()

    TiffImages.save(filepath, data)
    @test all(data .== TiffImages.load(filepath))
end


@testset "Software tag, issue #60" begin
    filepath = get_example("house.tif")
    img = TiffImages.load(filepath)
    ifd = TiffImages.IFD(UInt32)
    ifd[TiffImages.SOFTWARE] = "test"

    img2 = TiffImages.DenseTaggedImage(Gray{Float64}.(img.data), ifd);
    path, io = mktemp()
    write(io, img2)
    img3 = TiffImages.load(path)
    @test occursin("test;", ifds(img3)[TiffImages.SOFTWARE].data)
end

@testset "DenseTaggedImage with unusual bit depth (#181)" begin
    filepath = tempname()
    for C in (Gray, RGB)
        for T in (N0f8, N3f5, N4f12, N13f19, N12f52)
            for size in (1,10,100,567)
                data = C{T}.(rand(size, size))
                TiffImages.save(filepath, data)

                data_saveload = TiffImages.load(filepath)

                @test data_saveload.data == data
            end
        end
    end
end
