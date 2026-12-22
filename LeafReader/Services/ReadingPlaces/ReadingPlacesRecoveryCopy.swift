import CoreLocation
import Foundation

/// Kept with the protected journal so deleting and marking a copy stale are one write.
struct ReadingPlacesRecoveryHistory: Codable, Equatable {
    var revision = 0
    var resetVersion = 0
    var lastDeletionRevision = 0
    var erasedVisits: Set<UUID> = []
    var restored: [UUID: Int] = [:]
}

/// A private, per-source-device snapshot. This format is separate from book sync and exports.
struct ReadingPlacesRecoveryCopy: Codable, Equatable, Sendable {
    enum Failure: Error, Equatable {
        case invalid, stale, unavailable, downloadPending, uploadPending
    }

    var formatVersion = 1
    var device: UUID
    var savedAt: Date
    var revision: Int
    var resetVersion: Int
    var erasedVisits: Set<UUID>
    var snapshot: ReadingPlaceJournal.Contents

    func validated(for expectedDevice: UUID) throws -> Self {
        guard formatVersion == 1, device == expectedDevice,
              revision >= 0, revision < Int.max, (0...revision).contains(resetVersion),
              snapshot.version == 1, snapshot.recovery == nil, snapshot.nextOrder < Int.max, snapshot.nextOrder > 0,
              savedAt.timeIntervalSinceReferenceDate.isFinite,
              Set(snapshot.visits.map(\.id)).count == snapshot.visits.count else { throw Failure.invalid }
        for (id, area) in snapshot.areas {
            let coordinate = CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude)
            guard id == area.id, CLLocationCoordinate2DIsValid(coordinate),
                  area.radius.isFinite, area.radius > 0 else { throw Failure.invalid }
        }
        for (fingerprint, edition) in snapshot.editions where fingerprint != edition.fingerprint {
            throw Failure.invalid
        }
        for visit in snapshot.visits {
            guard visit.order >= 1, visit.order < snapshot.nextOrder,
                  snapshot.editions[visit.edition] != nil,
                  visit.areaID.map({ snapshot.areas[$0] != nil }) != false,
                  !erasedVisits.contains(visit.id) else { throw Failure.invalid }
            if let position = visit.position {
                guard visit.areaID != nil, position.isValid else { throw Failure.invalid }
            }
        }
        return self
    }

    /// Conflicting cloud versions can remain after a replacement. The highest
    /// revision wins only if it includes all known removals and reset generations.
    static func latest(_ versions: [Self], device: UUID) throws -> Self {
        let verified = try versions.map { try $0.validated(for: device) }
        guard let newest = verified.max(by: { ($0.revision, $0.savedAt) < ($1.revision, $1.savedAt) }) else {
            throw Failure.unavailable
        }
        for old in verified {
            guard old.resetVersion <= newest.resetVersion,
                  old.erasedVisits.isSubset(of: newest.erasedVisits),
                  old.revision != newest.revision || old.hasSameJournal(as: newest) else { throw Failure.stale }
        }
        return newest
    }

    func hasSameJournal(as other: Self) -> Bool {
        device == other.device && revision == other.revision && resetVersion == other.resetVersion
            && erasedVisits == other.erasedVisits && snapshot == other.snapshot
    }
}
