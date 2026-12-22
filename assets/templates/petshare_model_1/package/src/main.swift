import Foundation

do {
    let a = CommandLine.arguments
    guard a.count >= 2 else { throw Failure("Usage: native scan GALLERY OUTPUT | cutout IMAGE SPEC OUTPUT | render CONFIG PLAN OUTPUT") }
    switch a[1] {
    case "scan":
        guard a.count == 4 else { throw Failure("scan needs GALLERY OUTPUT") }
        try scan(URL(fileURLWithPath:a[2]).standardizedFileURL, URL(fileURLWithPath:a[3]).standardizedFileURL)
    case "cutout":
        guard a.count == 5 else { throw Failure("cutout needs IMAGE SPEC OUTPUT") }
        try cutout(URL(fileURLWithPath:a[2]), URL(fileURLWithPath:a[3]), URL(fileURLWithPath:a[4]))
    case "render":
        guard a.count == 5 else { throw Failure("render needs CONFIG PLAN OUTPUT") }
        try render(URL(fileURLWithPath:a[2]), URL(fileURLWithPath:a[3]), URL(fileURLWithPath:a[4]))
    case "contacts":
        guard a.count == 4 else { throw Failure("contacts needs SCAN OUTPUT") }
        try contacts(URL(fileURLWithPath:a[2]), URL(fileURLWithPath:a[3]))
    default: throw Failure("Unknown command: \(a[1])")
    }
} catch {
    fputs("ERROR: \(error)\n", stderr)
    exit(1)
}
