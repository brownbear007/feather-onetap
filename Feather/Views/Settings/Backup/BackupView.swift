//
//  BackupView.swift
//  Feather
//

import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

// MARK: - View
struct BackupView: View {
	@State private var _working: String?
	@State private var _progress: Double = 0
	@State private var _importing = false

	// MARK: Body
	var body: some View {
		NBList(.localized("Backup & Restore")) {
			NBSection(.localized("Back Up")) {
				Button(.localized("Back Up Now"), systemImage: "archivebox") { _backUp() }
					.disabled(_working != nil)
			} footer: {
				Text(.localized("Saves sources, certificates, imported and signed apps, saved tweaks and settings as one .zip in Feather › Backups, then offers to share it. Use it to move Feather to a new bundle identifier, certificate or device."))
			}

			NBSection(.localized("Restore")) {
				Button(.localized("Restore from Backup…"), systemImage: "arrow.counterclockwise") { _importing = true }
					.disabled(_working != nil)
			} footer: {
				Text(.localized("Replaces everything in this Feather with the backup. Feather restarts to finish."))
			}

			if let working = _working {
				Section {
					HStack(spacing: 10) {
						ProgressView(value: _progress)
						Text(working).font(.footnote).foregroundStyle(.secondary)
					}
				}
			}
		}
		.fileImporter(isPresented: $_importing, allowedContentTypes: [.zip]) { result in
			if case .success(let url) = result { _restore(url) }
		}
	}

	// MARK: Actions
	private func _backUp() {
		_working = .localized("Backing up…")
		_progress = 0
		DispatchQueue.global(qos: .userInitiated).async {
			do {
				let file = try BackupManager.makeBackup { value in
					DispatchQueue.main.async { _progress = value }
				}
				DispatchQueue.main.async {
					_working = nil
					UIActivityViewController.show(activityItems: [file])
				}
			} catch {
				DispatchQueue.main.async {
					_working = nil
					UIAlertController.showAlertWithOk(title: .localized("Backup Failed"), message: error.localizedDescription)
				}
			}
		}
	}

	private func _restore(_ url: URL) {
		_working = .localized("Reading backup…")
		_progress = 0
		DispatchQueue.global(qos: .userInitiated).async {
			do {
				let manifest = try BackupManager.stageRestore(from: url) { value in
					DispatchQueue.main.async { _progress = value }
				}
				DispatchQueue.main.async {
					_working = nil
					let date = manifest.created.formatted(date: .abbreviated, time: .shortened)
					UIAlertController.showAlertWithOk(
						title: .localized("Ready to Restore"),
						message: .localized("Backup from \(date) (\(manifest.bundleIdentifier)). Feather restarts now to finish.")
					) {
						UIApplication.shared.suspendAndReopen()
					}
				}
			} catch {
				DispatchQueue.main.async {
					_working = nil
					UIAlertController.showAlertWithOk(title: .localized("Restore Failed"), message: error.localizedDescription)
				}
			}
		}
	}
}
