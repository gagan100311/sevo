using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.SpeechSynthesis;

namespace OpWin.Native;

/// Speaks with the Windows voice the user picked in Settings > Time & language > Speech
/// (Windows.Media.SpeechSynthesis). Runs on the PC; no voice files ship with Sevo.
internal sealed class SystemVoice : IDisposable
{
    private readonly SpeechSynthesizer _synthesizer = new();
    private readonly MediaPlayer _player = new() { AudioCategory = MediaPlayerAudioCategory.Speech };
    private int _generation;

    /// Raised when speech ends on its own (not after Stop). May arrive on any thread.
    public event Action? Finished;

    public SystemVoice()
    {
        // A little quicker than the system's normal rate (Gagan, 2026-12-12). The voice itself is
        // the one picked in Windows Settings.
        _synthesizer.Options.SpeakingRate = 1.1;
        _player.MediaEnded += (_, _) => Finished?.Invoke();
        _player.MediaFailed += (_, _) => Finished?.Invoke();
    }

    public async void Speak(string text)
    {
        var generation = ++_generation;
        try
        {
            var stream = await _synthesizer.SynthesizeTextToStreamAsync(text);
            if (generation != _generation) { stream.Dispose(); return; } // stopped or replaced meanwhile
            _player.Source = MediaSource.CreateFromStream(stream, stream.ContentType);
            _player.Play();
        }
        catch (Exception e)
        {
            System.Diagnostics.Debug.WriteLine($"Sevo: speech failed: {e.Message}");
            if (generation == _generation) Finished?.Invoke();
        }
    }

    /// Stops at once (barge-in).
    public void Stop()
    {
        _generation++;
        _player.Pause();
        _player.Source = null;
    }

    public void Dispose()
    {
        Stop();
        _player.Dispose();
        _synthesizer.Dispose();
    }
}
