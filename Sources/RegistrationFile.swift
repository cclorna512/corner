import Foundation

enum RegistrationFile {
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    // These are small UTF-8 objects. Reject excessive nesting before
    // Foundation parses even skipped fields. Ignore delimiters inside strings.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty, data.count <= 16_384 else { return nil }
        var quoted = false, escaped = false, depth = 0
        for byte in data {
            guard byte != 0 else { return nil }
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue } // backslash
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            switch byte {
            case 91, 123: // [ {
                depth += 1
                guard depth <= 16 else { return nil }
            case 93, 125: // ] }
                depth -= 1
                guard depth >= 0 else { return nil }
            default: break
            }
        }
        guard depth == 0, !quoted else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func readData(_ relativePath: String) -> Data? {
        let file = home.appendingPathComponent(relativePath)
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= 16_384 else { return nil }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
        guard count == data.count else { return nil }
        return data
    }
}
