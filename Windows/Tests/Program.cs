using System.Text.Json;
using Jump.Core;

using var cases = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory,"cases.json")));
foreach (var suite in cases.RootElement.EnumerateObject())
{
    if (suite.Value.GetArrayLength() == 0) throw new Exception($"Empty suite: {suite.Name}");
    foreach (var row in suite.Value.EnumerateArray())
    {
        string Text(string k) => row.GetProperty(k).GetString()!;
        bool passed = suite.Name switch {
            "matching" => Engine.Score(Text("query"),Text("title")) == row.GetProperty("score").Deserialize<int?>(),
            "ranking" => Engine.TopKeys(row.GetProperty("entries").EnumerateArray().Select(entry =>
                (entry.GetProperty("key").GetString()!, entry.GetProperty("score").GetDouble(),
                 entry.GetProperty("ageSeconds").GetDouble()))).SequenceEqual(row.GetProperty("order").Deserialize<string[]>()!),
            "math" => Engine.MathResult(Text("query")) == row.GetProperty("raw").GetString(),
            _ => throw new Exception($"Unhandled suite: {suite.Name}")
        };
        if (!passed) throw new Exception($"Failed: {suite.Name} {row}");
    }
    Console.WriteLine($"{suite.Name}: {suite.Value.GetArrayLength()} passed");
}
if (Engine.Rank(8, 14*86400) != 4 || Engine.Boost(1) != 24 || Engine.Score("gc","Google Chrome") is not > 0 or >= 500)
    throw new Exception("Ranking or subsequence mismatch");
foreach (var (query, expected) in new (string, string?)[] {
    ("-2^2","-4"), ("2^3^2","512"), ("2(3+4)","14"), ("5%2","1"),
    ("sqrt(-1)",null), ("2026-01-02",null), ("42",null), ("1,1+2",null),
    ("sin(pi)", "0"), ("ln(e)", "1"), (new string('-',100)+"1",null) })
    if (Engine.MathResult(query) != expected) throw new Exception($"Math: {query}");
