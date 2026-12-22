using System.Globalization;
using System.Text;

namespace Jump.Core;

public static partial class Engine
{
    public static double Rank(double score, double ageSeconds) =>
        double.IsFinite(score) ? Math.Max(0, score) * Math.Exp(-Math.Log(2) * Math.Max(0, ageSeconds) / (14 * 86400)) : 0;

    public static int Boost(double rank) =>
        (int)Math.Round(200 * (1 - Math.Exp(-Math.Max(rank, 0) / 8)), MidpointRounding.AwayFromZero);

    public static string[] TopKeys(IEnumerable<(string Key, double Score, double AgeSeconds)> items) =>
        items.GroupBy(x => x.Key, StringComparer.Ordinal)
            .OrderByDescending(g => g.Max(x => Rank(x.Score, x.AgeSeconds)))
            .ThenBy(g => g.Key, StringComparer.Ordinal).Select(g => g.Key).ToArray();

    static Rune[] Fold(string text) =>
        text.Normalize(NormalizationForm.FormKD).Replace("ß", "ss").EnumerateRunes()
            .Where(r => Rune.GetUnicodeCategory(r) != UnicodeCategory.NonSpacingMark).ToArray();

    public static int? Score(string query, string title)
    {
        if (query.Length == 0 || title.Length == 0) return null;
        var q = Fold(query);
        var t = Fold(title);
        int n = q.Length, m = t.Length;
        if (n == 0 || n > m) return null;
        bool Match(int i, int j) => Rune.ToLowerInvariant(q[i]) == Rune.ToLowerInvariant(t[j]);
        bool Boundary(int j) => j == 0 || !Rune.IsLetterOrDigit(t[j-1]) ||
            Rune.IsDigit(t[j-1]) != Rune.IsDigit(t[j]) && Rune.IsLetterOrDigit(t[j]) ||
            Rune.IsUpper(t[j]) && (Rune.IsLower(t[j-1]) ||
                Rune.IsUpper(t[j-1]) && j+1 < m && Rune.IsLower(t[j+1]));

        int best = 0, matched = 0;
        for (int j = 0; j < m; j++)
        {
            if (matched < n && Match(matched, j)) matched++;
            if (j+n > m || !Match(0,j)) continue;
            int i = 1;
            while (i < n && Match(i,j+i)) i++;
            if (i != n) continue;
            if (j == 0) return n == m ? 1000 : 850 + 129*n/m;
            best = Math.Max(best, (Boundary(j) ? 790 : 560) - Math.Min(j,36) + 40*n/m);
        }
        if (best > 0) return best;
        if (matched < n) return null;

        // Each row carries the best subsequence ending at each title character.
        var prev = new (int Score, int Streak)[m];
        var next = new (int Score, int Streak)[m];
        for (int i = 0; i < n; i++)
        {
            int adjusted = int.MinValue;
            for (int j = 0; j < m; j++)
            {
                next[j] = default;
                if (Match(i,j) && (i == 0 || adjusted != int.MinValue))
                {
                    int score = i == 0 ? (j == 0 ? 20 : -Math.Min(j*3,36)) : adjusted - j*8;
                    int streak = 1;
                    if (j > 0 && prev[j-1].Streak > 0)
                    {
                        var p = prev[j-1];
                        int contiguous = p.Score + 40 + Math.Min(8, p.Streak)*6;
                        if (contiguous >= score) (score, streak) = (contiguous, p.Streak+1);
                    }
                    next[j] = (score + 15 + (Boundary(j) ? 70 : 0), streak);
                }
                if (prev[j].Streak > 0) adjusted = Math.Max(adjusted, prev[j].Score + (j+1)*8);
            }
            (prev,next) = (next,prev);
        }
        int raw = prev.Where(x => x.Streak > 0).Max(x => x.Score);
        return Math.Clamp((int)((raw + 36*n/m) / (double)n / 80 * 499), 1, 499);
    }
}
