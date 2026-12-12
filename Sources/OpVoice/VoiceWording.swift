/// Fixed wording that voice speaks or shows. Like confirmations, it is never written by the model,
/// and it follows the Calm professional voice (docs/design/voice.md).
public enum VoiceWording {
    /// Spoken (and shown) when a Level 3 or 4 card is waiting. No spoken answer is taken for it.
    public static let needsClick = "This one needs a click on the card. I won't take a spoken yes for it."
    /// The transcript was empty or too short to be a request.
    public static let didNotCatch = "I didn't catch that."
    /// Click to talk heard no speech at all, so the microphone closed by itself.
    public static let heardNothing = "I didn't hear anything. Click the mic and speak, or type instead."
    /// A Level 2 card is waiting and the utterance was neither a yes nor a no from the list.
    public static let confirmHint = "Say confirm or cancel, or click the card."
    /// The microphone is not available (permission denied or no input device).
    public static let micUnavailable = "I can't use the microphone. You can allow it in system settings."
    /// Hold-to-talk before the speech model is downloaded.
    public static let needsModel = "Voice needs its speech model first. You can download it in Settings, under Voice."
    /// The first hold: the system is asking for microphone access.
    public static let allowMic = "Allow the microphone in the macOS prompt. Listening starts once you do."
    /// A request made while another task runs waits its turn.
    public static let queued = "Got it. I'll do that next."
    /// Spoken when a task finished without a written answer.
    public static let done = "Done. The details are in the task window."
    public static let failed = "That didn't work. The task window says why."
}
