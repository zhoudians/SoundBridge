using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace BTMix.Sender;

/// Captures what the default output device plays, as 48 kHz stereo Int16.
/// Call Start and Stop from the UI thread.
sealed class LoopbackCapture(Action<byte[], int, float> output) : IDisposable
{
    MMDevice? device;
    WasapiLoopbackCapture? capture;
    WasapiOut? keepAlive;
    bool mutedByUs;

    public bool Running => capture != null;
    /// Raised on a worker thread if the device disappears.
    public event Action? Failed;

    public void Start(bool mute)
    {
        Stop();
        try
        {
            using var all = new MMDeviceEnumerator();
            device = all.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            // Loopback delivers nothing while nothing plays; a silent stream keeps it flowing.
            keepAlive = new WasapiOut(device, AudioClientShareMode.Shared, true, 100);
            keepAlive.Init(new SilenceProvider(device.AudioClient.MixFormat));
            keepAlive.Play();

            var c = new WasapiLoopbackCapture(device);
            var buffer = new BufferedWaveProvider(c.WaveFormat) { ReadFully = false, DiscardOnBufferOverflow = true };
            ISampleProvider source = new Stereo(buffer.ToSampleProvider());
            if (source.WaveFormat.SampleRate != 48000) source = new WdlResamplingSampleProvider(source, 48000);
            var samples = new float[9600];
            var pcm = new byte[samples.Length * 2];
            c.DataAvailable += (_, e) =>
            {
                if (e.BytesRecorded == 0) return;
                buffer.AddSamples(e.Buffer, 0, e.BytesRecorded);
                int n;
                while ((n = source.Read(samples, 0, samples.Length)) > 0)
                {
                    var peak = 0f;
                    for (var i = 0; i < n; i++)
                    {
                        peak = Math.Max(peak, Math.Abs(samples[i]));
                        BitConverter.TryWriteBytes(pcm.AsSpan(i * 2), (short)(Math.Clamp(samples[i], -1f, 1f) * 32767));
                    }
                    output(pcm, n * 2, peak);
                }
            };
            c.RecordingStopped += (_, e) => { if (e.Exception != null) Failed?.Invoke(); };
            capture = c;
            c.StartRecording();
            // Muting the endpoint does not affect what loopback records.
            if (mute && !device.AudioEndpointVolume.Mute) { device.AudioEndpointVolume.Mute = true; mutedByUs = true; }
        }
        catch { Stop(); throw; }
    }

    public void Stop()
    {
        try { if (mutedByUs && device != null) device.AudioEndpointVolume.Mute = false; }
        catch (System.Runtime.InteropServices.COMException) { }  // device was unplugged
        mutedByUs = false;
        capture?.Dispose();
        keepAlive?.Dispose();
        device?.Dispose();
        capture = null; keepAlive = null; device = null;
    }

    public void Dispose() => Stop();

    /// Folds any channel layout to stereo.
    sealed class Stereo(ISampleProvider source) : ISampleProvider
    {
        float[] input = [];
        public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(source.WaveFormat.SampleRate, 2);

        public int Read(float[] d, int offset, int count)
        {
            var ch = source.WaveFormat.Channels;
            var want = count / 2 * ch;
            if (input.Length < want) input = new float[want];
            var frames = source.Read(input, 0, want) / ch;
            for (var i = 0; i < frames; i++)
            {
                var x = input.AsSpan(i * ch, ch);
                float l = x[0], r = ch > 1 ? x[1] : x[0];
                if (ch >= 6)  // FL FR FC LFE then left/right pairs
                {
                    l += 0.7f * x[2]; r += 0.7f * x[2];
                    for (var k = 4; k + 1 < ch; k += 2) { l += 0.5f * x[k]; r += 0.5f * x[k + 1]; }
                }
                d[offset + i * 2] = l;
                d[offset + i * 2 + 1] = r;
            }
            return frames * 2;
        }
    }
}

/// Reports default-output changes.
sealed class DeviceWatcher : IMMNotificationClient, IDisposable
{
    readonly MMDeviceEnumerator all = new();
    readonly Action changed;
    public DeviceWatcher(Action changed) { this.changed = changed; all.RegisterEndpointNotificationCallback(this); }
    public void OnDefaultDeviceChanged(DataFlow flow, Role role, string id) { if (flow == DataFlow.Render && role == Role.Multimedia) changed(); }
    public void OnDeviceStateChanged(string id, DeviceState s) { }
    public void OnDeviceAdded(string id) { }
    public void OnDeviceRemoved(string id) { }
    public void OnPropertyValueChanged(string id, PropertyKey key) { }
    public void Dispose() { all.UnregisterEndpointNotificationCallback(this); all.Dispose(); }
}
