using System.Globalization;
using System.Text.RegularExpressions;

namespace Jump.Core;

public static partial class Engine
{
    public static string? MathResult(string query)
    {
        string text = query.Trim().ToLowerInvariant();
        if (text.Length is 0 or > 1024 || Regex.IsMatch(text, @"^\d{4}-\d{1,2}-\d{1,2}$")) return null;
        try { return new Calculator(text).Run(); }
        catch (Exception e) when (e is ArithmeticException or FormatException) { return null; }
    }

    sealed class Calculator(string text)
    {
        int pos;
        bool operation, approximate;
        char Peek => pos < text.Length ? text[pos] : '\0';
        void Space() { while (char.IsWhiteSpace(Peek)) pos++; }

        public string? Run()
        {
            decimal result = Parse(0, 0);
            return operation && pos == text.Length
                ? result.ToString(approximate ? "0.############" : "0.############################", CultureInfo.InvariantCulture)
                : null;
        }

        // Powers associate right and bind more tightly than unary minus.
        decimal Parse(int precedence, int depth)
        {
            if (depth > 64) throw new FormatException();
            Space();
            decimal left;
            if (Peek is '-' or '+')
            {
                operation = true;
                left = (text[pos++] == '-' ? -1 : 1) * Parse(3,depth+1);
            }
            else left = Primary(depth);

            while (true)
            {
                Space();
                char op = Peek;
                bool implied = op == '(' || char.IsAsciiLetterOrDigit(op);
                if (implied) op = '*';
                int level = op switch { '+' or '-' => 1, '*' or '/' or '%' => 2, '^' => 3, _ => -1 };
                if (level < precedence) return left;
                if (!implied) pos++;
                operation = true;
                decimal right = Parse(op == '^' ? level : level+1, depth+1);
                left = op switch {
                    '+' => left + right, '-' => left - right, '*' => left * right,
                    '/' => left / right, '%' => left % right, _ => Power(left,right)
                };
            }
        }

        decimal Primary(int depth)
        {
            int start = pos;
            if (char.IsAsciiDigit(Peek) || Peek == '.')
            {
                while (char.IsAsciiDigit(Peek) || Peek is '.' or ',') pos++;
                string number = text[start..pos];
                if (!Regex.IsMatch(number, @"^(?:(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]*)?|\.[0-9]+)$"))
                    throw new FormatException();
                return decimal.Parse(number, CultureInfo.InvariantCulture);
            }
            while (char.IsAsciiLetter(Peek)) pos++;
            string name = text[start..pos];
            if (name == "pi") return Approx(Math.PI);
            if (name == "e") return Approx(Math.E);
            Space();
            if (Peek != '(') throw new FormatException();
            pos++;
            var x = Parse(0,depth+1);
            if (Peek != ')') throw new FormatException();
            pos++;
            if (name.Length == 0) return x;
            operation = true;
            return name switch {
                "abs" => Math.Abs(x), "round" => Math.Round(x, MidpointRounding.AwayFromZero),
                "floor" => Math.Floor(x), "ceil" => Math.Ceiling(x),
                "sqrt" => Approx(Math.Sqrt((double)x)), "sin" => Approx(Math.Sin((double)x)),
                "cos" => Approx(Math.Cos((double)x)), "tan" => Approx(Math.Tan((double)x)),
                "log" => Approx(Math.Log10((double)x)), "ln" => Approx(Math.Log((double)x)),
                _ => throw new FormatException()
            };
        }

        decimal Approx(double x)
        {
            approximate = true;
            return (decimal)(Math.Abs(x-Math.Round(x)) < 1e-12 ? Math.Round(x) : x);
        }

        decimal Power(decimal x, decimal y)
        {
            if (x == 0 && y <= 0 || Math.Abs(y) > 10000) throw new ArithmeticException();
            if (y != Math.Truncate(y)) return Approx(Math.Pow((double)x, (double)y));
            decimal result = 1;
            for (int n = (int)Math.Abs(y); n > 0; n >>= 1)
            {
                if ((n & 1) != 0) result *= x;
                if (n > 1) x *= x;
            }
            return y < 0 ? 1 / result : result;
        }
    }
}
