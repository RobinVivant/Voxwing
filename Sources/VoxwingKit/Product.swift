import Foundation

#if !os(macOS) || !arch(arm64)
#error("Voxwing requires macOS on Apple silicon.")
#endif

public enum Product {
    public static let name = "Voxwing"
    public static let bundleID = "com.robinvivant.Voxwing"
    public static let repository = URL(string: "https://github.com/RobinVivant/Voxwing")!
    public static let supportDirectory = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
}
