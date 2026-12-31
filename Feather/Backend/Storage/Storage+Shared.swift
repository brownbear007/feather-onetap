//
//  Storage+Shared.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import CoreData

// MARK: - Class extension: Apps (Shared)
extension Storage {
	func getUuidDirectory(for app: AppInfoPresentable) -> URL? {
		guard let uuid = app.uuid else { return nil }
		return app.isSigned
			? FileManager.default.signed(uuid)
			: FileManager.default.unsigned(uuid)
	}
	
	func getAppDirectory(for app: AppInfoPresentable) -> URL? {
		guard let url = getUuidDirectory(for: app) else { return nil }
		return FileManager.default.getPath(in: url, for: "app")
	}
	
	func deleteApp(for app: AppInfoPresentable) {
		// The entry goes first, and the files only once that is saved. The other way round, a save that
		// failed left an entry with no files: a second copy of the app with a blank icon.
		let url = getUuidDirectory(for: app)
		deleteSourceMetadata(for: app.uuid)
		if let object = app as? NSManagedObject {
			context.delete(object)
		}
		guard saveContextNow() else { return }
		if let url {
			try? FileManager.default.removeItem(at: url)
		}
	}
	
	/// Removes library entries whose files are gone; they cannot be installed, signed or exported.
	/// Does nothing for a folder that cannot be read. Main thread only.
	func removeEntriesWithoutFiles() {
		let signed = (try? context.fetch(Signed.fetchRequest() as NSFetchRequest<Signed>)) ?? []
		let imported = (try? context.fetch(Imported.fetchRequest() as NSFetchRequest<Imported>)) ?? []
		_removeEntries(signed, missingFrom: FileManager.default.signed)
		_removeEntries(imported, missingFrom: FileManager.default.unsigned)
	}
	
	private func _removeEntries(_ apps: [AppInfoPresentable], missingFrom folder: URL) {
		guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
		let present = Set(names)
		for app in apps {
			guard let uuid = app.uuid, !present.contains(uuid) else { continue }
			deleteApp(for: app)
		}
	}
	
	func getCertificate(from app: AppInfoPresentable) -> CertificatePair? {
		if let signed = app as? Signed {
			return signed.certificate
		}
		return nil
	}
}

// MARK: - Helpers
struct AnyApp: Identifiable {
	let base: AppInfoPresentable
	var archive: Bool = false
	
	var id: String {
		base.uuid ?? UUID().uuidString
	}
}

protocol AppInfoPresentable {
	var name: String? { get }
	var version: String? { get }
	var identifier: String? { get }
	var date: Date? { get }
	var icon: String? { get }
	var uuid: String? { get }
	var source: URL? { get }
	var isSigned: Bool { get }
	
}

extension Signed: AppInfoPresentable {
	var isSigned: Bool { true }
}

extension Imported: AppInfoPresentable {
	var isSigned: Bool { false }
}
