using System.Globalization;

namespace OpWin;

/// `OpWin --measure-open N`: opens and closes the warm Quick Panel N times,
/// prints p50 and p95 warm-open latency as JSON (same shape as OpMac), then quits.
/// Target: under 200 ms.
internal static class LatencyBenchmark
{
    public static void Run(QuickPanelWindow panel, int runs, Action quit)
    {
        var samples = new List<double>();
        var queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();

        void Next()
        {
            if (samples.Count >= runs)
            {
                Finish(samples);
                quit();
                return;
            }
            panel.Show(QuickPanelWindow.Trigger.Benchmark, ms =>
            {
                samples.Add(ms);
                panel.Hide();
                After(150, Next);
            });
        }

        void After(int ms, Action action)
        {
            var timer = queue.CreateTimer();
            timer.Interval = TimeSpan.FromMilliseconds(ms);
            timer.IsRepeating = false;
            timer.Tick += (_, _) => action();
            timer.Start();
        }

        // Let launch settle so the first sample is a warm open.
        After(1000, Next);
    }

    private static void Finish(List<double> samples)
    {
        var sorted = samples.OrderBy(x => x).ToArray();
        double Percentile(double p) => sorted.Length == 0
            ? double.NaN
            : sorted[Math.Min(sorted.Length - 1, (int)Math.Round((sorted.Length - 1) * p))];
        double p50 = Percentile(0.5), p95 = Percentile(0.95), max = sorted.LastOrDefault(double.NaN);
        var json = string.Format(CultureInfo.InvariantCulture,
            "{{\"metric\":\"quickPanelWarmOpenMs\",\"runs\":{0},\"p50\":{1:0.00},\"p95\":{2:0.00},\"max\":{3:0.00},\"targetMs\":200,\"pass\":{4}}}",
            sorted.Length, p50, p95, max, p95 < 200 ? "true" : "false");
        Console.WriteLine(json);
        var path = Path.Combine(AppContext.BaseDirectory, "benchmark.json");
        File.WriteAllText(path, json);
    }
}
