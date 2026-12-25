"""The `interval` type."""
from zou.types.from_sql import FromSQL, FromSQLError
from zou.types.scan import _Scanner, _text_of, _write_time
from zou.types.to_sql import ToSQL, ToSQLOutput
from zou.types.value import Value
from zou.types.value_ref import ValueRef


struct Interval(Equatable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """An `interval`: a number of months, of days, and of microseconds.

    Postgres keeps them apart because months and days differ in length. Each can be negative.

    Two intervals are equal if all three numbers are. Postgres also takes 1 month for equal to 30 days, and 1 day to
    24 hours. For the same reason there is no `<`: compare intervals in SQL.
    """

    var months: Int32
    """The months, including 12 for each year."""
    var days: Int32
    """The days."""
    var microseconds: Int64
    """The hours, minutes and seconds, in microseconds."""

    comptime infinity = Self(months=Int32.max, days=Int32.max, microseconds=Int64.max)
    """Longer than every other interval. Needs Postgres 17."""
    comptime negative_infinity = Self(months=Int32.min, days=Int32.min, microseconds=Int64.min)
    """Shorter than every other interval. Needs Postgres 17."""

    def __init__(out self, *, months: Int32 = 0, days: Int32 = 0, microseconds: Int64 = 0):
        """Creates an interval.

        Args:
            months: The months.
            days: The days.
            microseconds: The microseconds.
        """
        self.months = months
        self.days = days
        self.microseconds = microseconds

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads an `interval`. The session's `IntervalStyle` must be `postgres`, the default.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be an `interval`.
            FromSQLError.other: If the value is a text in another form.
        """
        var text = _text_of(value, "INTERVAL")
        guard case .some(interval) = _parse_interval(text) else:
            raise FromSQLError.other(
                Error(t"'{text}' is not an interval in the form zou reads, which needs IntervalStyle 'postgres'")
            )
        self = interval

    def is_finite(self) -> Bool:
        """Returns whether this is neither `infinity` nor `negative_infinity`.

        Returns:
            True if it is a normal interval.
        """
        return self != materialize[Self.infinity]() and self != materialize[Self.negative_infinity]()

    def write_to(self, mut writer: Some[Writer]):
        """Writes the interval as Postgres prints it, such as `1 year 2 mons -3 days +04:05:06.7`.

        Args:
            writer: The writer to write to.
        """
        if not self.is_finite():
            writer.write("infinity" if self.months > 0 else "-infinity")
            return
        var months = Int(self.months)
        # Rounded towards zero, so that years and months have the same sign.
        var years = abs(months) // 12 * (-1 if months < 0 else 1)
        var is_first = True
        var after_negative = False
        for part in [(years, "year"), (months - years * 12, "mon"), (Int(self.days), "day")]:
            var value = part[0]
            if value == 0:
                continue
            if not is_first:
                writer.write(" ")
            if after_negative and value > 0:
                writer.write("+")
            writer.write(value, " ", part[1], "" if value == 1 else "s")
            is_first = False
            after_negative = value < 0
        if self.microseconds == 0 and not is_first:
            return
        if not is_first:
            writer.write(" ")
        if self.microseconds < 0:
            writer.write("-")
        elif after_negative:
            writer.write("+")
        # Negating as unsigned also works for Int64.MIN.
        var magnitude = UInt64(self.microseconds)
        _write_time(writer, UInt64(0) - magnitude if self.microseconds < 0 else magnitude)

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the interval to a SQL parameter, in a form that means the same with every `IntervalStyle`.

        Returns:
            Its text form.
        """
        if not self.is_finite():
            return Value.text(String(self))
        # With IntervalStyle 'sql_standard', a minus in front applies to everything after it that has no sign.
        var text = String()
        text.write("+" if self.months >= 0 else "", self.months, " mons ")
        text.write("+" if self.days >= 0 else "", self.days, " days ")
        text.write("+" if self.microseconds >= 0 else "", self.microseconds, " microseconds")
        return Value.text(text^)


def _parse_interval(text: StringSpan) -> Optional[Interval]:
    """Reads an interval printed with IntervalStyle 'postgres'. Returns None if it has another form."""
    if text == "infinity":
        return materialize[Interval.infinity]()
    if text == "-infinity":
        return materialize[Interval.negative_infinity]()
    var scanner = _Scanner(text)
    var months = 0
    var days = 0
    while True:
        var is_negative = scanner.take("-")
        if not is_negative:
            _ = scanner.take("+")
        guard case .some(number) = scanner.digits(1, 10) else:
            return None
        if scanner.take(":"):
            # Hours, which come last.
            guard case .some(minutes) = scanner.digits(2, 2) else:
                return None
            if not scanner.take(":"):
                return None
            guard case .some(seconds) = scanner.digits(2, 2) else:
                return None
            guard case .some(fraction) = scanner.fraction() else:
                return None
            if not scanner.at_end():
                return None
            # As unsigned, because the smallest Int64 has no positive counterpart.
            var magnitude = UInt64(number * 3600 + minutes * 60 + seconds) * 1_000_000 + UInt64(fraction)
            return Interval(
                months=Int32(months),
                days=Int32(days),
                microseconds=Int64(UInt64(0) - magnitude if is_negative else magnitude),
            )
        var value = -number if is_negative else number
        # The plural comes first, because the singular is the start of it.
        if scanner.take(" years") or scanner.take(" year"):
            months += value * 12
        elif scanner.take(" mons") or scanner.take(" mon"):
            months += value
        elif scanner.take(" days") or scanner.take(" day"):
            days = value
        else:
            return None
        if scanner.at_end():
            return Interval(months=Int32(months), days=Int32(days))
        if not scanner.take(" "):
            return None
