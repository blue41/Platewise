import Foundation
import PlateCore

#if os(macOS)
let status = await PlateCompare.run(arguments: Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment)
exit(status)
#else
print("plate-compare runs on a Mac.")
#endif
