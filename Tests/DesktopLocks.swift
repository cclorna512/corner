import Foundation

func testDesktopLocks() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: directory) }
    func count() -> Int32 { ac_open_thread_locks(getpid(), directory.path) }
    func marker(_ name: String = UUID().uuidString) throws -> URL {
        let url = directory.appendingPathComponent(name + ".lock")
        try Data().write(to: url)
        return url
    }
    let first = try marker(), second = try marker()
    let unrelated = try FileHandle(forWritingTo: marker("directory"))
    defer { try? unrelated.close() }
    check(count() == 0, "ignore closed markers and unrelated open files")
    let handle = try FileHandle(forWritingTo: first)
    let duplicate = try FileHandle(forWritingTo: first)
    check(count() == 1, "one thread for multiple descriptors")
    let other = try FileHandle(forWritingTo: second)
    check(count() == 2, "two distinct open markers")
    try duplicate.close()
    try handle.close()
    check(count() == 1, "released thread disappears even with stale file")
    try other.close()
    check(count() == 0, "all markers released")
    let link = directory.appendingPathComponent("link")
    try files.createSymbolicLink(at: link, withDestinationURL: directory)
    check(ac_open_thread_locks(getpid(), link.path) < 0, "refuse redirected marker directory")
    print("PASS metadata-only thread marker count, duplicate descriptors, unload, stale and redirected files")
}
