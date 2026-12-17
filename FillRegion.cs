namespace vcarve
{
    internal sealed class FillRegion
    {
        private const double Flatness = 0.0001;
        private const double GeometryTolerance = 2 * Flatness + 1e-9;
        private readonly List<LineSegment> _edges = new();
        private readonly bool _evenOdd;

        public FillRegion(IEnumerable<Segment> segments, bool evenOdd)
        {
            _evenOdd = evenOdd;
            foreach (var subpath in segments.Where(s => s is not JoinSegment).GroupBy(s => s.pathIdx))
            {
                foreach (var segment in subpath)
                {
                    switch (segment)
                    {
                        case LineSegment line:
                            _edges.Add(line);
                            break;
                        case QuadraticBezierSegment curve:
                            Flatten(curve.Start, curve.Control, curve.End, 0);
                            break;
                        case CubicBezierSegment curve:
                            Flatten(curve.Start, curve.Control1, curve.Control2, curve.End, 0);
                            break;
                        default:
                            throw new NotSupportedException($"Unsupported fill boundary segment {segment.GetType().Name}.");
                    }
                }
                var start = subpath.First().Start;
                var end = subpath.Last().End;
                if (start != end) _edges.Add(new LineSegment(end, start));
            }
        }

        private static Point Midpoint(Point a, Point b) => (a + b) / 2;

        private static double DistanceToLine(Point p, Point a, Point b)
            => new LineSegment(a, b).ClosestPoint(p).distance;

        private void Flatten(Point a, Point control, Point b, int depth)
        {
            if (DistanceToLine(control, a, b) <= Flatness)
            {
                _edges.Add(new LineSegment(a, b));
                return;
            }
            if (depth >= 30) throw new InvalidOperationException("Could not flatten quadratic curve.");
            var ac = Midpoint(a, control);
            var cb = Midpoint(control, b);
            var mid = Midpoint(ac, cb);
            Flatten(a, ac, mid, depth + 1);
            Flatten(mid, cb, b, depth + 1);
        }

        private void Flatten(Point a, Point c1, Point c2, Point b, int depth)
        {
            if (Math.Max(DistanceToLine(c1, a, b), DistanceToLine(c2, a, b)) <= Flatness)
            {
                _edges.Add(new LineSegment(a, b));
                return;
            }
            if (depth >= 30) throw new InvalidOperationException("Could not flatten cubic curve.");
            var a1 = Midpoint(a, c1);
            var c12 = Midpoint(c1, c2);
            var c2b = Midpoint(c2, b);
            var left = Midpoint(a1, c12);
            var right = Midpoint(c12, c2b);
            var mid = Midpoint(left, right);
            Flatten(a, a1, left, mid, depth + 1);
            Flatten(mid, right, c2b, b, depth + 1);
        }

        public bool Contains(Point p)
        {
            var winding = 0;
            foreach (var edge in _edges)
            {
                var a = edge.Start;
                var b = edge.End;
                if ((a.y <= p.y && b.y > p.y) || (b.y <= p.y && a.y > p.y))
                {
                    var x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y);
                    if (x > p.x) winding += b.y > a.y ? 1 : -1;
                }
            }
            return _evenOdd ? Math.Abs(winding) % 2 == 1 : winding != 0;
        }

        public bool ContainsCircle(Point center, double radius)
        {
            if (!double.IsFinite(center.x) || !double.IsFinite(center.y) || !double.IsFinite(radius) || radius < 0)
                return false;
            if (radius == 0) return true;
            if (!Contains(center)) return false;
            foreach (var edge in _edges)
            {
                var box = edge.BoundingBox();
                if (center.x + radius < box.MinX || center.x - radius > box.MaxX ||
                    center.y + radius < box.MinY || center.y - radius > box.MaxY)
                    continue;
                if (edge.ClosestPoint(center).distance < radius - GeometryTolerance)
                    return false;
            }
            return true;
        }

        public double MaximumRadius(Point center, double limit)
        {
            if (!Contains(center)) return 0;
            var minimum = limit;
            foreach (var edge in _edges)
            {
                var box = edge.BoundingBox();
                if (center.x + minimum < box.MinX || center.x - minimum > box.MaxX ||
                    center.y + minimum < box.MinY || center.y - minimum > box.MaxY)
                    continue;
                minimum = Math.Min(minimum, edge.ClosestPoint(center).distance + GeometryTolerance);
            }
            return minimum;
        }

        public bool ContainsMove(Point start, double startRadius, Point end, double endRadius)
        {
            if (startRadius == 0 && endRadius == 0) return true;
            var middle = Midpoint(start, end);
            if (!Contains(middle)) return false;

            var radius = Math.Max(startRadius, endRadius);
            var minX = Math.Min(start.x, end.x) - radius;
            var maxX = Math.Max(start.x, end.x) + radius;
            var minY = Math.Min(start.y, end.y) - radius;
            var maxY = Math.Max(start.y, end.y) + radius;
            var delta = end - start;
            foreach (var edge in _edges)
            {
                var box = edge.BoundingBox();
                if (maxX < box.MinX || minX > box.MaxX || maxY < box.MinY || minY > box.MaxY)
                    continue;

                var edgeVector = edge.End - edge.Start;
                var cross = delta.x * edgeVector.y - delta.y * edgeVector.x;
                if (Math.Abs(cross) > 1e-14)
                {
                    var offset = edge.Start - start;
                    var t = (offset.x * edgeVector.y - offset.y * edgeVector.x) / cross;
                    var u = (offset.x * delta.y - offset.y * delta.x) / cross;
                    if (t > 1e-10 && t < 1 - 1e-10 && u >= 0 && u <= 1)
                        return false;
                }

                double Clearance(double t)
                {
                    var center = start + delta * t;
                    var r = startRadius + (endRadius - startRadius) * t;
                    return edge.ClosestPoint(center).distance - r;
                }

                // Distance to a line segment minus a linearly varying radius is convex.
                double left = 0, right = 1;
                for (var i = 0; i < 36; i++)
                {
                    var t1 = (2 * left + right) / 3;
                    var t2 = (left + 2 * right) / 3;
                    if (Clearance(t1) < Clearance(t2)) right = t2;
                    else left = t1;
                }
                var uncertainty = (delta.Length + Math.Abs(endRadius - startRadius)) * (right - left) / 2;
                if (Clearance((left + right) / 2) - uncertainty < -GeometryTolerance)
                    return false;
            }
            return true;
        }
    }
}
