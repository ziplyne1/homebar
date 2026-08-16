import Foundation
import SwiftData

@Model
final class WatchedEntity {
    var entityID: String
    var displayName: String
    var sortOrder: Int

    init(entityID: String, displayName: String? = nil, sortOrder: Int = 0) {
        self.entityID = entityID
        self.displayName = displayName ?? entityID
        self.sortOrder = sortOrder
    }
}
