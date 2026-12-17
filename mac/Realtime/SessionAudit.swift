import Foundation

/// In-memory diagnostics for the current/last task, written only on explicit
/// export. Never collect images, arguments, prompts, titles or credentials.
@MainActor final class RTSessionAudit {
    private(set) var starts = 0
    private var events = [[String:Any]]()
    private static let kinds:Set<String> = [
        "request_started","network","decision","turn_failed","item_ready","semantic_registered",
        "step_bound","step_verified","spatial_ready","post","receipt","receipt_unknown","feedback",
        "visual_feedback_unknown","plan_invalidated","stale","cancellation","task_completed","stopped"
    ]
    private static let numbers:Set<String> = [
        "at","seq","action_id","request_id","intent_version","geometry_epoch","target_epoch","step",
        "provisional","lookahead","local","ok","steps","count","down","frame_seq","shown","request",
        "encode_start","encode_end","base64_end","preencode_hit","upload_end","first_token",
        "first_action_ready","parsed","stream_end","http_status","not_sent","invalid_stream",
        "stream_parse_failure","stream_trailer_failure","stream_missing_completion",
        "tool_target_plan","tool_follow_target","tool_click","tool_done","tool_stop","tool_other",
        "item_rejected","requested_none","recurring_required","output_mismatch",
        "reasoning_tokens","input_tokens","output_tokens","cached_tokens"
    ]
    private static let tags:Set<String> = ["kind","cause","op","reason","binding","trigger","condition","completion_source","source"]
    func record(_ event:[String:Any]) {
        guard let kind = event["kind"] as? String, Self.kinds.contains(kind) else { return }
        if kind == "request_started" { starts += 1 }
        var row = [String:Any]()
        for (key,value) in event {
            if Self.numbers.contains(key), let n = value as? NSNumber, n.doubleValue.isFinite { row[key] = n }
            if Self.tags.contains(key), let tag = value as? String,
               tag.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }) {
                row[key] = tag
            }
        }
        events.append(row)
    }
    func data() throws -> Data {
        try JSONSerialization.data(withJSONObject:["version":1,"starts":starts,"events":events],options:[.sortedKeys])
    }
}
