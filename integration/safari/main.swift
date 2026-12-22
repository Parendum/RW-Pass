import Foundation

// A stand-in for NSExtensionContext for the command-line integration test.
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { exit(1) }
let result = try SafariSocket.exchange(request, at: CommandLine.arguments[1])
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
