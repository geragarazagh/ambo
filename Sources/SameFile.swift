// Whether two files hold the same bytes: a text pasted twice is written twice, under two names, and is still one file to the person.
// Shared with the iPhone's app.
import Foundation

enum SameFile {
    /// The bytes are read only when the sizes are the same, which they hardly ever are by chance.
    static func are(_ a: URL, _ b: URL) -> Bool {
        func size(_ u: URL) -> Int? {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
            return v.fileSize
        }
        guard let n = size(a), n == size(b) else { return false }
        return FileManager.default.contentsEqual(atPath: a.path, andPath: b.path)
    }
}
