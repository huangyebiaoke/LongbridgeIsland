import Foundation
import Compression

/// 长桥 WS 的响应体可能带 gzip 压缩（包头 gzip 位为 1）。
/// 不处理会导致「拿到数据但解析为空」，表现为行情不更新 —— 必须实现。
enum Gzip {
    /// 解 gzip / zlib 流。失败返回 nil。
    static func decompress(_ data: Data) -> Data? {
        guard data.count > 18 else { return nil }
        let bytes = [UInt8](data)

        // gzip 魔数 0x1f 0x8b
        guard bytes[0] == 0x1f, bytes[1] == 0x8b else {
            // 不是 gzip，可能是裸 deflate / zlib
            return inflate(data)
        }

        let flags = bytes[3]
        var offset = 10

        // FEXTRA
        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + xlen
        }
        // FNAME (以 0 结尾)
        if flags & 0x08 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FCOMMENT
        if flags & 0x10 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FHCRC
        if flags & 0x02 != 0 { offset += 2 }

        guard offset < bytes.count - 8 else { return nil }

        // 末 4 字节是 ISIZE（解压后长度，小端）
        let trailer = bytes.count - 4
        let isize = Int(bytes[trailer])
            | (Int(bytes[trailer + 1]) << 8)
            | (Int(bytes[trailer + 2]) << 16)
            | (Int(bytes[trailer + 3]) << 24)
        guard isize > 0 else { return nil }

        let payload = data.subdata(in: offset..<(data.count - 8))
        return inflate(payload, expectedSize: isize)
    }

    /// raw deflate 解压（Compression 的 COMPRESSION_ZLIB 即 RFC1951 raw deflate）
    private static func inflate(_ data: Data, expectedSize: Int? = nil) -> Data? {
        // 预留空间：优先用 gzip 头里声明的长度，否则逐级放大重试
        var capacity = expectedSize ?? max(data.count * 8, 64 * 1024)

        for _ in 0..<5 {
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { buffer.deallocate() }

            let written = data.withUnsafeBytes { raw -> Int in
                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    buffer, capacity, src, data.count, nil, COMPRESSION_ZLIB
                )
            }

            if written > 0 {
                return Data(bytes: buffer, count: written)
            }
            // 输出空间不够时压缩库返回 0，放大再试
            capacity *= 4
        }
        return nil
    }
}
