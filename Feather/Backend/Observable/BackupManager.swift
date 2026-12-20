//
//  BackupManager.swift
//  Feather
//
//  Moves everything Feather keeps from one install to another, including one signed with a
//  different bundle identifier, where iOS gives the app a new, empty container.
//

import Foundation
import CoreData
import OSLog
import Zip

/// A backup is one .zip with, at its root, the database, the settings and every item of Documents
/// (certificates, imported and signed apps, archives, saved tweaks, the pairing file). A restore is
/// unpacked into Library/PendingRestore and applied at the next launch, before the database opens,
/// so nothing is replaced under a running Core Data stack.
enum BackupManager {
	static let formatVersion = 1

	private static let manifestName = "_feather-backup.json"
	private static let storeName = "_feather-store.sqlite"
	private static let defaultsName = "_feather-defaults.plist"
	/// Not carried: earlier backups (a backup would contain all the ones before it) and the system's
	/// own folders.
	private static let skippedDocuments: Set<String> = ["Backups", "Inbox", ".Trash"]

	private static let logger = Logger(subsystem: "Feather", category: "Backup")
	private static var fm: FileManager { .default }

	struct Manifest: Codable {
		let format: Int
		let created: Date
		let bundleIdentifier: String
		let appVersion: String
	}

	enum BackupError: LocalizedError {
		case noStore
		case notABackup
		case newerFormat(Int)

		var errorDescription: String? {
			switch self {
			case .noStore: return .localized("Feather's database could not be found.")
			case .notABackup: return .localized("This file is not a Feather backup.")
			case .newerFormat(let format): return .localized("This backup was made by a newer Feather (format \(format)). Update Feather first.")
			}
		}
	}

	static var backupsDirectory: URL {
		URL.documentsDirectory.appendingPathComponent("Backups", isDirectory: true)
	}

	private static var pendingDirectory: URL {
		fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("PendingRestore", isDirectory: true)
	}

	/// Where NSPersistentContainer(name: "Feather") keeps its store; known before the container exists.
	private static var liveStoreURL: URL {
		NSPersistentContainer.defaultDirectoryURL().appendingPathComponent("Feather.sqlite")
	}

	// MARK: Back up

	/// Writes a backup into Documents/Backups and returns it. Call off the main thread.
	static func makeBackup(progress: ((Double) -> Void)? = nil) throws -> URL {
		let work = fm.temporaryDirectory.appendingPathComponent("FeatherBackup-\(UUID().uuidString)", isDirectory: true)
		try fm.createDirectory(at: work, withIntermediateDirectories: true)
		defer { try? fm.removeItem(at: work) }

		// The database: a consistent single-file copy (no -wal/-shm), taken through the coordinator.
		DispatchQueue.main.sync {
			let context = Storage.shared.context
			if context.hasChanges { try? context.save() }
		}
		let coordinator = Storage.shared.container.persistentStoreCoordinator
		guard let source = coordinator.persistentStores.first?.url ?? Storage.shared.container.persistentStoreDescriptions.first?.url else {
			throw BackupError.noStore
		}
		let storeCopy = work.appendingPathComponent(storeName)
		try coordinator.replacePersistentStore(
			at: storeCopy,
			destinationOptions: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]],
			withPersistentStoreFrom: source,
			sourceOptions: nil,
			ofType: NSSQLiteStoreType
		)

		// The settings, including the remembered signing options for each app.
		UserDefaults.standard.synchronize()
		let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
		let defaultsCopy = work.appendingPathComponent(defaultsName)
		try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0).write(to: defaultsCopy)

		let manifest = Manifest(
			format: formatVersion,
			created: Date(),
			bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
			appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
		)
		let manifestCopy = work.appendingPathComponent(manifestName)
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		try encoder.encode(manifest).write(to: manifestCopy)

		let documents = try fm.contentsOfDirectory(at: URL.documentsDirectory, includingPropertiesForKeys: nil)
			.filter { !skippedDocuments.contains($0.lastPathComponent) }

		try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
		let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
		let output = backupsDirectory.appendingPathComponent("Feather-Backup-\(stamp).zip")
		try? fm.removeItem(at: output)
		try Zip.zipFiles(
			paths: [manifestCopy, storeCopy, defaultsCopy] + documents,
			zipFilePath: output,
			password: nil,
			compression: .BestSpeed,
			progress: progress
		)
		logger.info("backup written: \(output.lastPathComponent, privacy: .public), \(documents.count) Documents items")
		return output
	}

	// MARK: Restore

	/// Unpacks a backup to be applied at the next launch. Call off the main thread. Throws, and
	/// leaves nothing pending, if the file is not a usable backup.
	static func stageRestore(from file: URL, progress: ((Double) -> Void)? = nil) throws -> Manifest {
		let accessing = file.startAccessingSecurityScopedResource()
		defer { if accessing { file.stopAccessingSecurityScopedResource() } }

		// Zip only opens files it knows by extension; work on a copy named .zip.
		let local = fm.temporaryDirectory.appendingPathComponent("FeatherRestore-\(UUID().uuidString).zip")
		try fm.copyItem(at: file, to: local)
		defer { try? fm.removeItem(at: local) }

		try? fm.removeItem(at: pendingDirectory)
		try fm.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
		do {
			try Zip.unzipFile(local, destination: pendingDirectory, overwrite: true, password: nil, progress: progress)
			let manifest = try readManifest(in: pendingDirectory)
			guard fm.fileExists(atPath: pendingDirectory.appendingPathComponent(storeName).path) else { throw BackupError.notABackup }
			logger.info("restore staged from \(manifest.bundleIdentifier, privacy: .public) \(manifest.appVersion, privacy: .public)")
			return manifest
		} catch {
			try? fm.removeItem(at: pendingDirectory)
			throw error
		}
	}

	private static func readManifest(in directory: URL) throws -> Manifest {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		guard
			let data = try? Data(contentsOf: directory.appendingPathComponent(manifestName)),
			let manifest = try? decoder.decode(Manifest.self, from: data)
		else {
			throw BackupError.notABackup
		}
		guard manifest.format <= formatVersion else { throw BackupError.newerFormat(manifest.format) }
		return manifest
	}

	/// Applies a staged restore. Runs from Storage's init, before the database is opened.
	static func applyPendingRestore() {
		let pending = pendingDirectory
		guard (try? readManifest(in: pending)) != nil else {
			try? fm.removeItem(at: pending)
			return
		}
		defer { try? fm.removeItem(at: pending) }

		// Database: drop the current store and its journal, put the backup's in its place.
		let store = liveStoreURL
		for suffix in ["", "-wal", "-shm"] {
			try? fm.removeItem(at: URL(fileURLWithPath: store.path + suffix))
		}
		try? fm.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
		do {
			try fm.moveItem(at: pending.appendingPathComponent(storeName), to: store)
		} catch {
			logger.error("restore: database not moved: \(error.localizedDescription, privacy: .public)")
			return
		}

		// Settings, under this install's own bundle identifier.
		if
			let data = try? Data(contentsOf: pending.appendingPathComponent(defaultsName)),
			let domain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			let identifier = Bundle.main.bundleIdentifier
		{
			UserDefaults.standard.setPersistentDomain(domain, forName: identifier)
			UserDefaults.standard.synchronize()
		}

		// Documents: everything the backup has replaces what is here; earlier backups stay.
		let documents = URL.documentsDirectory
		if let current = try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil) {
			for item in current where !skippedDocuments.contains(item.lastPathComponent) {
				try? fm.removeItem(at: item)
			}
		}
		let special: Set<String> = [manifestName, storeName, defaultsName]
		if let items = try? fm.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil) {
			for item in items where !special.contains(item.lastPathComponent) {
				let destination = documents.appendingPathComponent(item.lastPathComponent)
				try? fm.removeItem(at: destination)
				do {
					try fm.moveItem(at: item, to: destination)
				} catch {
					logger.error("restore: \(item.lastPathComponent, privacy: .public) not moved: \(error.localizedDescription, privacy: .public)")
				}
			}
		}
		UserDefaults.standard.set(Date(), forKey: "feather.backup.restoredAt")
		logger.info("restore applied")
	}
}
