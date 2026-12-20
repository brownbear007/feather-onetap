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
	@State private var _ready: BackupManager.Manifest?
	@State private var _failure: String?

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
		// Feather's own UIKit picker, as for IPAs and certificates: SwiftUI's fileImporter opened from
		// a Settings page did nothing on iPad (the picker stayed open after a file was tapped).
		.sheet(isPresented: $_importing) {
			FileImporterRepresentableView(allowedContentTypes: [.zip], allowsMultipleSelection: false) { urls in
				_importing = false
				guard let url = urls.first else { return }
				// Let the picker finish closing before the work and its alert start.
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { _restore(url) }
			}
			.ignoresSafeArea()
		}
		// SwiftUI alerts, not UIKit ones: a UIKit alert presented while the file picker is still
		// closing is dropped without a word, which made a finished restore look like nothing happened.
		.alert(.localized("Ready to Restore"), isPresented: Binding(get: { _ready != nil }, set: { if !$0 { _ready = nil } })) {
			Button(.localized("Restart Now")) { UIApplication.shared.suspendAndReopen() }
		} message: {
			if let manifest = _ready {
				Text(.localized("Backup from \(manifest.created.formatted(date: .abbreviated, time: .shortened)) (\(manifest.bundleIdentifier)). Feather restarts to finish."))
			}
		}
		.alert(.localized("Restore Failed"), isPresented: Binding(get: { _failure != nil }, set: { if !$0 { _failure = nil } })) {
			Button(.localized("OK"), role: .cancel) {}
		} message: {
			Text(_failure ?? "")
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
					_ready = manifest
				}
			} catch {
				DispatchQueue.main.async {
					_working = nil
					_failure = error.localizedDescription
				}
			}
		}
	}
}
