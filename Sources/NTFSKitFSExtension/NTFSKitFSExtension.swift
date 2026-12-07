import ExtensionFoundation
import FSKit

@available(macOS 15.4, *)
@main
struct NTFSKitFSExtension: UnaryFileSystemExtension {
    let fileSystem = NTFSFileSystem()
}
