import ExtensionFoundation
import FSKit
import Foundation

final class DroidFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations, @unchecked Sendable {
    func probeResource(resource: FSResource) async throws -> FSProbeResult {
        guard let resource = resource as? FSGenericURLResource,
              let (serial, name) = DroidResourceURL.parse(resource.url) else {
            return .notRecognized
        }
        return .recognized(name: name, containerID: FSContainerIdentifier(uuid: DroidVolume.uuid(for: serial)))
    }

    func loadResource(resource: FSResource, options: FSTaskOptions) async throws -> FSVolume {
        guard let resource = resource as? FSGenericURLResource,
              let (serial, name) = DroidResourceURL.parse(resource.url) else {
            throw POSIXError(.EINVAL)
        }
        // Fail early if the phone is gone, instead of mounting an empty volume.
        guard (try? ADBClient.shared.devices())?.contains(where: { $0.serial == serial && $0.isOnline }) == true else {
            throw POSIXError(.ENXIO)
        }
        containerStatus = .ready
        return DroidVolume(serial: serial, name: name)
    }

    func unloadResource(resource: FSResource, options: FSTaskOptions) async throws {}
}

@main
struct DroidFileSystemExtension: UnaryFileSystemExtension {
    let fileSystem = DroidFileSystem()
}
