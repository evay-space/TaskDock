@main
struct PunkSyncSelfTest {
    static func main() {
        let folder: Set<String> = ["main", "eh"]
        let main = PunkSyncDevices(localID: "main", ehID: "eh", folderIDs: folder)
        precondition(main?.peerID == "eh" && main?.peerTitle == "EH机" && main?.localTitle == "主力机")
        let eh = PunkSyncDevices(localID: "eh", ehID: "eh", folderIDs: folder)
        precondition(eh?.peerID == "main" && eh?.peerTitle == "主力机" && eh?.localTitle == "EH机")
        precondition(PunkSyncDevices(localID: "other", ehID: "eh", folderIDs: folder) == nil)
        precondition(PunkSyncDevices(localID: "eh", ehID: "eh", folderIDs: ["eh"]) == nil)

        let finished = PunkSyncCounts(completion: 100, needItems: 0, needDeletes: 0, needBytes: 0)
        let deleting = PunkSyncCounts(completion: 100, needItems: 0, needDeletes: 1, needBytes: 0)
        let copying = PunkSyncCounts(completion: 83.8, needItems: 1, needDeletes: 0, needBytes: 123)
        precondition(!finished.pending && finished.percent == 100)
        precondition(deleting.pending && deleting.percent == 99 && deleting.progress == 0.99)
        precondition(deleting.shouldDisplayInstead(of: finished))
        precondition(!finished.shouldDisplayInstead(of: copying))
        precondition(copying.shouldDisplayInstead(of: deleting) && copying.percent == 84)
        print("PUNK_SYNC_OK paired-devices pending-deletions progress")
    }
}
