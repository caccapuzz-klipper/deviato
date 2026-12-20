#if canImport(zlib)
import zlib
#else
import CZlib
#endif
import Foundation

public enum GzipError: Error, Sendable {
    case emptyData
    case initFailed(Int32)
    case inflateFailed(Int32)
    case deflateFailed(Int32)
}

/// Portable gzip compression/decompression backed by system zlib (works on both iOS and Linux WSL).
public enum GzipCodec {
    public static func decompress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { throw GzipError.emptyData }

        var stream = z_stream()
        // 15 + 32 enables automatic gzip/zlib header detection.
        let initStatus = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { throw GzipError.initFailed(initStatus) }
        defer { inflateEnd(&stream) }

        let chunkSize = 64 * 1024
        var output = Data()
        output.reserveCapacity(max(data.count * 4, chunkSize))

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK

        data.withUnsafeBytes { rawInput in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                buffer.withUnsafeMutableBufferPointer { rawOutput in
                    stream.next_out = rawOutput.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let outBase = rawOutput.baseAddress {
                        output.append(outBase, count: produced)
                    }
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw GzipError.inflateFailed(status)
        }
        return output
    }

    public static func compress(_ data: Data) throws -> Data {
        var stream = z_stream()
        // 15 + 16 produces standard gzip format.
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { throw GzipError.initFailed(initStatus) }
        defer { deflateEnd(&stream) }

        let chunkSize = 32 * 1024
        var output = Data()
        output.reserveCapacity(max(data.count / 2, 1024))
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK

        data.withUnsafeBytes { rawInput in
            if let base = rawInput.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
                stream.avail_in = uInt(data.count)
            } else {
                stream.next_in = nil
                stream.avail_in = 0
            }

            repeat {
                buffer.withUnsafeMutableBufferPointer { rawOutput in
                    stream.next_out = rawOutput.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let outBase = rawOutput.baseAddress {
                        output.append(outBase, count: produced)
                    }
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw GzipError.deflateFailed(status)
        }
        return output
    }
}
