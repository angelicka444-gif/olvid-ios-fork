/*
 *  Olvid for iOS
 *  Copyright © 2019-2026 Olvid SAS
 *
 *  This file is part of Olvid for iOS.
 *
 *  Olvid is free software: you can redistribute it and/or modify
 *  it under the terms of the GNU Affero General Public License, version 3,
 *  as published by the Free Software Foundation.
 *
 *  Olvid is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU Affero General Public License for more details.
 *
 *  You should have received a copy of the GNU Affero General Public License
 *  along with Olvid.  If not, see <https://www.gnu.org/licenses/>.
 */

import XCTest
import CoreData
import ObvCrypto
import ObvTypes
import ObvAppTypes
@testable import ObvUICoreData


final class PersistedDiscussionWallpaperDeletionTests: XCTestCase {

    func testWallpaperIsKeptOnRollbackAndRemovedAfterDiscussionDeletionIsSaved() async throws {
        let modelContext = try FetchedResultsControllerSortDescriptorTests.makeInMemoryObvMessengerContext()
        let model = try XCTUnwrap(modelContext.persistentStoreCoordinator?.managedObjectModel)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(
            ofType: NSInMemoryStoreType,
            configurationName: nil,
            at: nil,
            options: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator

        let discussionIdentifier = try await context.perform {
            let identifier = try Self.makeOneToOneDiscussion(in: context)
            try context.save()
            return identifier
        }

        let wallpaper = Data([0xFF, 0xD8, 0xFF, 0x42])
        try await DiscussionWallpaperStore.save(wallpaper, for: discussionIdentifier)

        // A rolled-back Core Data deletion must not remove the corresponding file.
        try await context.perform {
            guard let discussion = try PersistedDiscussion.getPersistedDiscussion(
                discussionIdentifier: discussionIdentifier,
                within: context) else {
                throw TestError.discussionNotFound
            }
            try discussion.deletePersistedDiscussionFromDatabase()
            context.rollback()
        }
        let wallpaperAfterRollback = await DiscussionWallpaperStore.loadData(for: discussionIdentifier)
        XCTAssertEqual(wallpaperAfterRollback, wallpaper)

        // The didSave hook performs the filesystem cleanup asynchronously.
        try await context.perform {
            guard let discussion = try PersistedDiscussion.getPersistedDiscussion(
                discussionIdentifier: discussionIdentifier,
                within: context) else {
                throw TestError.discussionNotFound
            }
            try discussion.deletePersistedDiscussionFromDatabase()
            try context.save()
        }

        for _ in 0..<100 {
            if await DiscussionWallpaperStore.loadData(for: discussionIdentifier) == nil {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let wallpaperAfterDeletion = await DiscussionWallpaperStore.loadData(for: discussionIdentifier)
        XCTAssertNil(wallpaperAfterDeletion)
    }

    func testWallpaperIsRemovedWhenOwnedIdentityCascadeDeletesDiscussion() async throws {
        let modelContext = try FetchedResultsControllerSortDescriptorTests.makeInMemoryObvMessengerContext()
        let model = try XCTUnwrap(modelContext.persistentStoreCoordinator?.managedObjectModel)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(
            ofType: NSInMemoryStoreType,
            configurationName: nil,
            at: nil,
            options: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator

        let fixture = try await context.perform {
            let identifier = try Self.makeOneToOneDiscussion(in: context)
            let request = NSFetchRequest<PersistedObvOwnedIdentity>(
                entityName: PersistedObvOwnedIdentity.entityName)
            let ownedIdentity = try XCTUnwrap(context.fetch(request).first)
            try context.save()
            return (identifier, ownedIdentity.objectID.uriRepresentation().absoluteString)
        }

        let wallpaper = Data([0xFF, 0xD8, 0xFF, 0x55])
        try await DiscussionWallpaperStore.save(wallpaper, for: fixture.0)
        let savedWallpaper = await DiscussionWallpaperStore.loadData(for: fixture.0)
        XCTAssertEqual(savedWallpaper, wallpaper)

        // Rolling back deletion of the owning profile must retain every discussion wallpaper.
        try await context.perform {
            guard let objectIDURL = URL(string: fixture.1),
                  let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: objectIDURL),
                  let ownedIdentity = try context.existingObject(with: objectID) as? PersistedObvOwnedIdentity else {
                throw TestError.ownedIdentityNotFound
            }
            try ownedIdentity.delete()
            context.rollback()
        }
        let wallpaperAfterProfileRollback = await DiscussionWallpaperStore.loadData(for: fixture.0)
        XCTAssertEqual(wallpaperAfterProfileRollback, wallpaper)

        // Saving the profile deletion cascades to its discussion and then removes the local file.
        try await context.perform {
            guard let objectIDURL = URL(string: fixture.1),
                  let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: objectIDURL),
                  let ownedIdentity = try context.existingObject(with: objectID) as? PersistedObvOwnedIdentity else {
                throw TestError.ownedIdentityNotFound
            }
            try ownedIdentity.delete()
            try context.save()
        }

        for _ in 0..<100 {
            if await DiscussionWallpaperStore.loadData(for: fixture.0) == nil {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let wallpaperAfterCascadeDeletion = await DiscussionWallpaperStore.loadData(for: fixture.0)
        XCTAssertNil(wallpaperAfterCascadeDeletion)
    }

    private static func makeOneToOneDiscussion(in context: NSManagedObjectContext) throws -> ObvDiscussionIdentifier {
        let ownedDetails = try ObvIdentityCoreDetails(
            firstName: "Wallpaper",
            lastName: "Owner",
            company: nil,
            position: nil,
            signedUserDetails: nil)
        let ownedIdentity = ObvOwnedIdentity(
            cryptoId: FetchedResultsControllerSortDescriptorTests.ownedCryptoId,
            publishedIdentityDetails: ObvIdentityDetails(coreDetails: ownedDetails, photoURL: nil),
            isActive: true,
            isKeycloakManaged: false)
        let persistedOwnedIdentity = try XCTUnwrap(PersistedObvOwnedIdentity(
            ownedIdentity: ownedIdentity,
            isRestoringSyncSnapshotOrBackup: true,
            within: context))

        let contactDetails = try ObvIdentityCoreDetails(
            firstName: "Wallpaper",
            lastName: "Contact",
            company: nil,
            position: nil,
            signedUserDetails: nil)
        let contactIdentity = ObvContactIdentity(
            contactCryptoId: FetchedResultsControllerSortDescriptorTests.contactCryptoId,
            trustedIdentityDetails: ObvIdentityDetails(coreDetails: contactDetails, photoURL: nil),
            publishedIdentityDetails: nil,
            ownedCryptoId: FetchedResultsControllerSortDescriptorTests.ownedCryptoId,
            isCertifiedByOwnKeycloak: false,
            isActive: true,
            isRevokedAsCompromised: false,
            isOneToOne: true,
            wasRecentlyOnline: false)
        let persistedContact = try persistedOwnedIdentity.addOrUpdateContact(
            with: contactIdentity,
            isRestoringSyncSnapshotOrBackup: false).contact
        let discussion = try PersistedOneToOneDiscussion.createPersistedOneToOneDiscussion(
            for: persistedContact,
            status: .active,
            isRestoringSyncSnapshotOrBackup: true)
        return try discussion.discussionIdentifier
    }

    private enum TestError: Error {
        case discussionNotFound
        case ownedIdentityNotFound
    }

}
