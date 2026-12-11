using System.Runtime.InteropServices;

namespace OpWin.Native;

/// The default microphone through winmm's waveIn API, at 16 kHz mono 16-bit (what speech-to-text
/// takes; Windows' audio engine converts from the device format). Audio stays in memory: each
/// 50 ms buffer goes straight to the core (op_voice_audio), which keeps it only while a hold lasts.
///
/// waveIn is used without callbacks: a background thread checks the buffers' "done" flags every
/// 10 ms, so no native code calls into .NET.
internal sealed class MicCapture : IDisposable
{
    private const int Rate = 16_000, BufferMs = 50, Buffers = 6;
    private const int BufferBytes = Rate / 1000 * BufferMs * 2;
    private const uint WAVE_MAPPER = unchecked((uint)-1), CALLBACK_NULL = 0, WHDR_DONE = 0x1, WHDR_PREPARED = 0x2;

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX
    {
        public ushort wFormatTag, nChannels;
        public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEHDR
    {
        public IntPtr lpData;
        public uint dwBufferLength, dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags, dwLoops;
        public IntPtr lpNext, reserved;
    }

    [DllImport("winmm.dll")] private static extern uint waveInOpen(out IntPtr handle, uint device, ref WAVEFORMATEX format, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern uint waveInPrepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInUnprepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInAddBuffer(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInStart(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint waveInReset(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint waveInClose(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint waveInGetNumDevs();

    private static readonly int HeaderSize = Marshal.SizeOf<WAVEHDR>();
    private static readonly int FlagsOffset = (int)Marshal.OffsetOf<WAVEHDR>(nameof(WAVEHDR.dwFlags));
    private static readonly int RecordedOffset = (int)Marshal.OffsetOf<WAVEHDR>(nameof(WAVEHDR.dwBytesRecorded));

    private readonly object _gate = new();
    private IntPtr _device;
    private readonly List<IntPtr> _headers = [];
    private Thread? _poller;
    private volatile bool _running;

    /// The level of the latest buffer (0 to 1), for the panel's meter. Raised on the capture thread.
    public event Action<float>? Level;

    public bool IsRunning => _running;

    /// Opens the default microphone. False when there is none, or Windows' microphone privacy
    /// setting blocks desktop apps (Settings > Privacy & security > Microphone).
    public bool Start()
    {
        lock (_gate)
        {
            if (_running) return true;
            if (waveInGetNumDevs() == 0) return false;
            var format = new WAVEFORMATEX
            {
                wFormatTag = 1, nChannels = 1, nSamplesPerSec = Rate, wBitsPerSample = 16,
                nBlockAlign = 2, nAvgBytesPerSec = Rate * 2, cbSize = 0,
            };
            if (waveInOpen(out _device, WAVE_MAPPER, ref format, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL) != 0)
            {
                _device = IntPtr.Zero;
                return false;
            }
            for (var i = 0; i < Buffers; i++)
            {
                var header = Marshal.AllocHGlobal(HeaderSize);
                Marshal.StructureToPtr(new WAVEHDR { lpData = Marshal.AllocHGlobal(BufferBytes), dwBufferLength = BufferBytes }, header, false);
                waveInPrepareHeader(_device, header, (uint)HeaderSize);
                waveInAddBuffer(_device, header, (uint)HeaderSize);
                _headers.Add(header);
            }
            if (waveInStart(_device) != 0)
            {
                Close();
                return false;
            }
            _running = true;
            _poller = new Thread(Poll) { IsBackground = true, Name = "Sevo microphone" };
            _poller.Start();
            return true;
        }
    }

    /// Stops and hands the last partly filled buffers to the core before returning, so the end of
    /// what was said is kept.
    public void Stop()
    {
        lock (_gate)
        {
            if (!_running) return;
            _running = false;
        }
        _poller?.Join(500);
        lock (_gate)
        {
            waveInReset(_device); // marks every queued buffer done
            foreach (var header in _headers) Deliver(header);
            Close();
        }
    }

    private void Poll()
    {
        while (_running)
        {
            lock (_gate)
            {
                if (!_running) break;
                foreach (var header in _headers)
                {
                    if ((Marshal.ReadInt32(header, FlagsOffset) & WHDR_DONE) == 0) continue;
                    Deliver(header);
                    Marshal.WriteInt32(header, RecordedOffset, 0);
                    Marshal.WriteInt32(header, FlagsOffset, (int)WHDR_PREPARED);
                    waveInAddBuffer(_device, header, (uint)HeaderSize);
                }
            }
            Thread.Sleep(10);
        }
    }

    private void Deliver(IntPtr header)
    {
        if ((Marshal.ReadInt32(header, FlagsOffset) & WHDR_DONE) == 0) return;
        var bytes = Marshal.ReadInt32(header, RecordedOffset);
        if (bytes < 2) return;
        var data = Marshal.ReadIntPtr(header); // lpData is the first field
        var pcm = new short[bytes / 2];
        Marshal.Copy(data, pcm, 0, pcm.Length);
        var samples = new float[pcm.Length];
        for (var i = 0; i < pcm.Length; i++) samples[i] = pcm[i] / 32768f;
        Marshal.WriteInt32(header, RecordedOffset, 0);
        Level?.Invoke(CoreBridge.VoiceAudio(samples, samples.Length, Rate, 1));
    }

    private void Close()
    {
        foreach (var header in _headers)
        {
            waveInUnprepareHeader(_device, header, (uint)HeaderSize);
            Marshal.FreeHGlobal(Marshal.ReadIntPtr(header));
            Marshal.FreeHGlobal(header);
        }
        _headers.Clear();
        if (_device != IntPtr.Zero) waveInClose(_device);
        _device = IntPtr.Zero;
    }

    public void Dispose() => Stop();
}
