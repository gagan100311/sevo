/// Fixed wording that voice speaks or shows. Like confirmations, it is never written by the model,
/// and it follows the Calm professional voice (docs/design/voice.md).
public enum VoiceWording {
    /// Spoken (and shown) when a Level 3 or 4 card is waiting. No spoken answer is taken for it.
    public static let needsClick = "This one needs a click on the card. I won't take a spoken yes for it."
    /// The transcript was empty or too short to be a request.
    public static let didNotCatch = "I didn't catch that."
    /// A Level 2 card is waiting and the utterance was neither a yes nor a no from the list.
    public static let confirmHint = "Say confirm or cancel, or click the card."
    /// The microphone is not available (permission denied or no input device).
    public static let micUnavailable = "I can't use the microphone. You can allow it in system settings."
}
