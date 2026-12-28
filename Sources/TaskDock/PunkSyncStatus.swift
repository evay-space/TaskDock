struct PunkSyncDevices {
    let peerID: String
    let localTitle: String
    let peerTitle: String

    init?(localID: String, ehID: String, folderIDs: Set<String>) {
        guard folderIDs.contains(localID), folderIDs.contains(ehID) else { return nil }
        if localID == ehID {
            let peers = folderIDs.subtracting([localID])
            guard peers.count == 1, let peer = peers.first else { return nil }
            peerID = peer
            localTitle = "EH机"
            peerTitle = "主力机"
        } else {
            peerID = ehID
            localTitle = "主力机"
            peerTitle = "EH机"
        }
    }
}

struct PunkSyncCounts: Decodable {
    let completion: Double
    let needItems, needDeletes, needBytes: Int

    var pending: Bool {
        needItems > 0 || needDeletes > 0 || needBytes > 0 || completion < 100
    }

    var progress: Double {
        guard completion.isFinite else { return 0 }
        return min(pending ? 0.99 : 1, max(0, completion / 100))
    }

    var percent: Int { Int((progress * 100).rounded()) }

    func shouldDisplayInstead(of peer: Self) -> Bool {
        pending && (!peer.pending || completion < peer.completion)
    }
}
