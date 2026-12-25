"""The `date`, `time`, `timestamp` and `timestamptz` types.

They hold what Postgres stores, so every value it has fits, including `infinity`, years BC and years after 9999. Only the
ISO form is read, which no other `DateStyle` can be mistaken for: it is the only one to start with four digits.
"""
from zou.types.from_sql import FromSQL, FromSQLError
from zou.types.scan import _Scanner, _text_of, _write_padded, _write_time
from zou.types.to_sql import ToSQL, ToSQLOutput
from zou.types.value import Value
from zou.types.value_ref import ValueRef


comptime _DAY: Int64 = 86_400_000_000
"""The microseconds of a day."""
comptime _UNIX_EPOCH: Int64 = -10_957 * _DAY
"""1970-01-01, counted from 2000-01-01."""
comptime _FIRST_DAY = -2_451_545
"""The first day Postgres supports, 4714-11-24 BC, counted from 2000-01-01."""
comptime _LAST_DATE = 2_145_031_948
"""The last `date`, 5874897-12-31."""
comptime _LAST_TIMESTAMP_DAY = 106_751_982
"""The last day of a `timestamp`, 294276-12-31."""


struct Date(Comparable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """A `date`, in the Gregorian calendar."""

    var days: Int32
    """The days since 2000-01-01, or the largest or smallest Int32 for the infinities."""

    comptime infinity = Self(days=Int32.max)
    """Later than every other date."""
    comptime negative_infinity = Self(days=Int32.min)
    """Earlier than every other date."""

    def __init__(out self, *, days: Int32):
        """Creates a date from what Postgres stores.

        Args:
            days: The days since 2000-01-01.
        """
        self.days = days

    def __init__(out self, year: Int, month: Int, day: Int) raises:
        """Creates a date.

        Args:
            year: The year. As in Postgres, -1 is 1 BC, and there is no year 0.
            month: The month, starting with 1.
            day: The day of the month, starting with 1.

        Raises:
            If there is no such date, or Postgres doesn't support it.
        """
        var days = _checked_days(year, month, day)
        if not _FIRST_DAY <= days <= _LAST_DATE:
            raise Error("the date is out of range")
        self.days = Int32(days)

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads a `date`. The session's `DateStyle` must be `ISO`, the default.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be a `date`.
            FromSQLError.other: If the value is a text in another form.
        """
        var text = _text_of(value, "DATE")
        try:
            self = Self.parse(text)
        except e:
            raise FromSQLError.other(e^)

    @staticmethod
    def parse(text: StringSpan) raises -> Self:
        """Reads a date as Postgres prints it, such as `2024-01-31`, `0044-03-15 BC` or `infinity`.

        Args:
            text: The text.

        Returns:
            The date.

        Raises:
            If the text has another form, or there is no such date.
        """
        if text == "infinity":
            return materialize[Self.infinity]()
        if text == "-infinity":
            return materialize[Self.negative_infinity]()
        var scanner = _Scanner(text)
        var parts = _scan_date(scanner)
        var is_bc = scanner.take(" BC")
        if not parts or not scanner.at_end():
            raise Error(t"'{text}' is not a date in ISO form")
        var year, month, day = parts.value()
        return Self(-year if is_bc else year, month, day)

    def is_finite(self) -> Bool:
        """Returns whether this is neither `infinity` nor `negative_infinity`.

        Returns:
            True if it is a normal date.
        """
        return self.days != Int32.max and self.days != Int32.min

    def year(self) raises -> Int:
        """Returns the year.

        Returns:
            The year; -1 is 1 BC.

        Raises:
            If the date is infinite.
        """
        return self._parts()[0]

    def month(self) raises -> Int:
        """Returns the month.

        Returns:
            The month, from 1 to 12.

        Raises:
            If the date is infinite.
        """
        return self._parts()[1]

    def day(self) raises -> Int:
        """Returns the day of the month.

        Returns:
            The day, from 1 to 31.

        Raises:
            If the date is infinite.
        """
        return self._parts()[2]

    def _parts(self) raises -> Tuple[Int, Int, Int]:
        if not self.is_finite():
            raise Error("an infinite date has no year, month or day")
        return _from_days(Int(self.days))

    def __lt__(self, other: Self) -> Bool:
        """Compares two dates.

        Args:
            other: The other date.

        Returns:
            Whether this one is earlier.
        """
        return self.days < other.days

    def write_to(self, mut writer: Some[Writer]):
        """Writes the date in the form `parse()` reads.

        Args:
            writer: The writer to write to.
        """
        if not self.is_finite():
            writer.write("infinity" if self.days > 0 else "-infinity")
            return
        _write_date(writer, Int(self.days))
        if _is_bc(Int(self.days)):
            writer.write(" BC")

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the date to a SQL parameter. Postgres reads the ISO form with every `DateStyle`.

        Returns:
            Its text form.
        """
        return Value.text(String(self))


struct Time(Comparable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """A `time` of day, without a time zone.

    `timetz` can't be read as this type, only as a `String`.
    """

    var microseconds: Int64
    """The microseconds since midnight."""

    def __init__(out self, *, microseconds: Int64):
        """Creates a time from what Postgres stores.

        Args:
            microseconds: The microseconds since midnight.
        """
        self.microseconds = microseconds

    def __init__(out self, hour: Int, minute: Int, second: Int = 0, microsecond: Int = 0) raises:
        """Creates a time.

        Args:
            hour: The hour, from 0 to 23. As in Postgres, 24:00:00 is also a time.
            minute: The minute.
            second: The second, from 0 to 59.
            microsecond: The microseconds after the second.

        Raises:
            If there is no such time.
        """
        var microseconds = Int64((hour * 60 + minute) * 60 + second) * 1_000_000 + Int64(microsecond)
        if (
            not (0 <= hour <= 24 and 0 <= minute <= 59 and 0 <= second <= 59 and 0 <= microsecond <= 999_999)
            or microseconds > _DAY
        ):
            raise Error(
                t"there is no time with hour {hour}, minute {minute}, second {second}, microsecond {microsecond}"
            )
        self.microseconds = microseconds

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads a `time`.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be a `time`.
            FromSQLError.other: If the value is a text in another form.
        """
        var text = _text_of(value, "TIME")
        try:
            self = Self.parse(text)
        except e:
            raise FromSQLError.other(e^)

    @staticmethod
    def parse(text: StringSpan) raises -> Self:
        """Reads a time such as `04:05:06` or `04:05:06.789`.

        Args:
            text: The text.

        Returns:
            The time.

        Raises:
            If the text has another form, or there is no such time.
        """
        var scanner = _Scanner(text)
        var parts = _scan_time(scanner)
        if not parts or not scanner.at_end():
            raise Error(t"'{text}' is not a time without a time zone")
        var hour, minute, second, microsecond = parts.value()
        return Self(hour, minute, second, microsecond)

    def hour(self) -> Int:
        """Returns the hour.

        Returns:
            The hour, from 0 to 24.
        """
        return Int(self.microseconds // 3_600_000_000)

    def minute(self) -> Int:
        """Returns the minute.

        Returns:
            The minute, from 0 to 59.
        """
        return Int(self.microseconds // 60_000_000 % 60)

    def second(self) -> Int:
        """Returns the second.

        Returns:
            The second, from 0 to 59.
        """
        return Int(self.microseconds // 1_000_000 % 60)

    def microsecond(self) -> Int:
        """Returns the microseconds after the second.

        Returns:
            The microseconds, from 0 to 999999.
        """
        return Int(self.microseconds % 1_000_000)

    def __lt__(self, other: Self) -> Bool:
        """Compares two times.

        Args:
            other: The other time.

        Returns:
            Whether this one is earlier.
        """
        return self.microseconds < other.microseconds

    def write_to(self, mut writer: Some[Writer]):
        """Writes the time in the form `parse()` reads.

        Args:
            writer: The writer to write to.
        """
        _write_time(writer, UInt64(self.microseconds))

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the time to a SQL parameter.

        Returns:
            Its text form.
        """
        return Value.text(String(self))


struct Timestamp(Comparable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """A `timestamp`: a date and time without a time zone, so it doesn't say which moment it is.

    Reading a `timestamptz` as this type raises. Postgres doesn't raise if this is written to a `timestamptz` column: it
    assumes the session's time zone. Use `TimestampTz` there.
    """

    var microseconds: Int64
    """The microseconds since 2000-01-01 00:00:00, or the largest or smallest Int64 for the infinities."""

    comptime infinity = Self(microseconds=Int64.max)
    """Later than every other timestamp."""
    comptime negative_infinity = Self(microseconds=Int64.min)
    """Earlier than every other timestamp."""

    def __init__(out self, *, microseconds: Int64):
        """Creates a timestamp from what Postgres stores.

        Args:
            microseconds: The microseconds since 2000-01-01 00:00:00.
        """
        self.microseconds = microseconds

    def __init__(out self, date: Date, time: Time = Time(microseconds=0)) raises:
        """Creates a timestamp.

        Args:
            date: The date. If it is infinite, so is the timestamp.
            time: The time of day.

        Raises:
            If the date is out of range: after the year 294276.
        """
        self.microseconds = _join(date, time)

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads a `timestamp`. The session's `DateStyle` must be `ISO`, the default.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be a `timestamp`.
            FromSQLError.other: If the value is a text in another form, such as a `timestamptz`.
        """
        var text = _text_of(value, "TIMESTAMP")
        try:
            self = Self.parse(text)
        except e:
            raise FromSQLError.other(e^)

    @staticmethod
    def parse(text: StringSpan) raises -> Self:
        """Reads a timestamp as Postgres prints it, such as `2024-01-31 04:05:06.789`. A `T` in the middle is fine.

        Args:
            text: The text.

        Returns:
            The timestamp.

        Raises:
            If the text has another form, such as one with a time zone, or there is no such date or time.
        """
        var microseconds, has_offset = _parse_timestamp(text)
        if has_offset:
            raise Error(t"'{text}' has a time zone: use `TimestampTz`")
        return Self(microseconds=microseconds)

    def is_finite(self) -> Bool:
        """Returns whether this is neither `infinity` nor `negative_infinity`.

        Returns:
            True if it is a normal timestamp.
        """
        return _is_finite(self.microseconds)

    def date(self) -> Date:
        """Returns the date.

        Returns:
            The date, which is infinite if the timestamp is.
        """
        return _date_of(self.microseconds)

    def time(self) raises -> Time:
        """Returns the time of day.

        Returns:
            The time.

        Raises:
            If the timestamp is infinite.
        """
        return _time_of(self.microseconds)

    def __lt__(self, other: Self) -> Bool:
        """Compares two timestamps.

        Args:
            other: The other timestamp.

        Returns:
            Whether this one is earlier.
        """
        return self.microseconds < other.microseconds

    def write_to(self, mut writer: Some[Writer]):
        """Writes the timestamp in the form `parse()` reads.

        Args:
            writer: The writer to write to.
        """
        _write_timestamp(writer, self.microseconds, "")

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the timestamp to a SQL parameter. Postgres reads the ISO form with every `DateStyle`.

        Returns:
            Its text form.
        """
        return Value.text(String(self))


struct TimestampTz(Comparable, FromSQL, Hashable, ImplicitlyCopyable, ToSQL, Writable):
    """A `timestamptz`: a moment in time, held in UTC.

    Despite its name, a `timestamptz` doesn't store a time zone. Postgres converts it to the session's when it prints it,
    and zou converts it back.

    Reading a `timestamp` as this type raises. Postgres doesn't raise if this is written to a `timestamp` column: it
    stores the date and time in UTC. Use `Timestamp` there.
    """

    var microseconds: Int64
    """The microseconds since 2000-01-01 00:00:00 UTC, or the largest or smallest Int64 for the infinities."""

    comptime infinity = Self(microseconds=Int64.max)
    """Later than every other moment."""
    comptime negative_infinity = Self(microseconds=Int64.min)
    """Earlier than every other moment."""

    def __init__(out self, *, microseconds: Int64):
        """Creates a moment from what Postgres stores.

        Args:
            microseconds: The microseconds since 2000-01-01 00:00:00 UTC. Not since 1970: see `from_unix()`.
        """
        self.microseconds = microseconds

    def __init__(out self, date: Date, time: Time = Time(microseconds=0)) raises:
        """Creates a moment.

        Args:
            date: The date in UTC. If it is infinite, so is the result.
            time: The time of day in UTC.

        Raises:
            If the date is out of range: after the year 294276.
        """
        self.microseconds = _join(date, time)

    def __init__(out self, value: ValueRef) raises FromSQLError:
        """Reads a `timestamptz`, in any time zone. The session's `DateStyle` must be `ISO`, the default.

        Args:
            value: The SQL value.

        Raises:
            FromSQLError.invalid_type: If the value is NULL or can't be a `timestamptz`.
            FromSQLError.other: If the value is a text in another form, such as a `timestamp`.
        """
        var text = _text_of(value, "TIMESTAMPTZ")
        try:
            self = Self.parse(text)
        except e:
            raise FromSQLError.other(e^)

    @staticmethod
    def parse(text: StringSpan) raises -> Self:
        """Reads a moment such as `2024-01-31 04:05:06.789+05:30` or `2024-01-31T04:05:06Z`.

        Args:
            text: The text.

        Returns:
            The moment.

        Raises:
            If the text has another form, such as one without an offset, or there is no such date or time.
        """
        var microseconds, has_offset = _parse_timestamp(text)
        if not _is_finite(microseconds):
            return Self(microseconds=microseconds)
        if not has_offset:
            raise Error(t"'{text}' has no time zone: use `Timestamp`")
        return Self(microseconds=microseconds)

    @staticmethod
    def from_unix(*, microseconds: Int64) raises -> Self:
        """Converts a Unix timestamp.

        Args:
            microseconds: The microseconds since 1970-01-01 00:00:00 UTC.

        Returns:
            The moment.

        Raises:
            If Postgres doesn't support it.
        """
        # Both limits are far enough from those of Int64 on the side the epoch moves the value to.
        if microseconds < Int64.min - _UNIX_EPOCH:
            raise Error("the timestamp is out of range")
        var result = microseconds + _UNIX_EPOCH
        _check_range(result)
        return Self(microseconds=result)

    def to_unix(self) raises -> Int64:
        """Converts to a Unix timestamp.

        Returns:
            The microseconds since 1970-01-01 00:00:00 UTC.

        Raises:
            If the moment is infinite, or in the last 30 years Postgres supports.
        """
        if not self.is_finite():
            raise Error("an infinite timestamp has no Unix timestamp")
        if self.microseconds > Int64.max + _UNIX_EPOCH:
            raise Error("the timestamp is out of range")
        return self.microseconds - _UNIX_EPOCH

    def is_finite(self) -> Bool:
        """Returns whether this is neither `infinity` nor `negative_infinity`.

        Returns:
            True if it is a normal moment.
        """
        return _is_finite(self.microseconds)

    def date(self) -> Date:
        """Returns the date in UTC.

        Returns:
            The date, which is infinite if the moment is.
        """
        return _date_of(self.microseconds)

    def time(self) raises -> Time:
        """Returns the time of day in UTC.

        Returns:
            The time.

        Raises:
            If the moment is infinite.
        """
        return _time_of(self.microseconds)

    def __lt__(self, other: Self) -> Bool:
        """Compares two moments.

        Args:
            other: The other moment.

        Returns:
            Whether this one is earlier.
        """
        return self.microseconds < other.microseconds

    def write_to(self, mut writer: Some[Writer]):
        """Writes the moment in the form `parse()` reads, in UTC.

        Args:
            writer: The writer to write to.
        """
        _write_timestamp(writer, self.microseconds, "+00")

    def to_sql[ref_origin: ImmOrigin, //](ref[ref_origin] self) -> ToSQLOutput[ref_origin]:
        """Converts the moment to a SQL parameter. Postgres reads the ISO form with every `DateStyle`.

        Returns:
            Its text form.
        """
        return Value.text(String(self))


def _to_days(year: Int, month: Int, day: Int) -> Int:
    """Returns the days since 2000-01-01. See http://howardhinnant.github.io/date_algorithms.html#days_from_civil."""
    # There is no year 0. Years start in March here, so that a leap day is the last day of one.
    var y = (year + 1 if year < 0 else year) - (1 if month <= 2 else 0)
    var era = y // 400
    var year_of_era = y - era * 400
    var day_of_year = (153 * (month - 3 if month > 2 else month + 9) + 2) // 5 + day - 1
    var day_of_era = year_of_era * 365 + year_of_era // 4 - year_of_era // 100 + day_of_year
    return era * 146_097 + day_of_era - 730_425


def _checked_days(year: Int, month: Int, day: Int) raises -> Int:
    """Returns the days since 2000-01-01 of a date that may be a little outside of the range Postgres supports."""
    # Checking the year first keeps the calculation from overflowing.
    if year != 0 and -4714 <= year <= 5_874_897 and 1 <= month <= 12 and 1 <= day <= 31:
        var days = _to_days(year, month, day)
        # A day the month doesn't have ends up in the next one.
        if _from_days(days) == (year, month, day):
            return days
    raise Error(t"there is no date with year {year}, month {month} and day {day}")


def _from_days(days: Int) -> Tuple[Int, Int, Int]:
    """Returns the year, month and day of the days since 2000-01-01. The reverse of `_to_days()`."""
    var z = days + 730_425
    var era = z // 146_097
    var day_of_era = z - era * 146_097
    var year_of_era = (day_of_era - day_of_era // 1460 + day_of_era // 36_524 - day_of_era // 146_096) // 365
    var day_of_year = day_of_era - (365 * year_of_era + year_of_era // 4 - year_of_era // 100)
    var month = (5 * day_of_year + 2) // 153
    var day = day_of_year - (153 * month + 2) // 5 + 1
    month = month + 3 if month < 10 else month - 9
    var year = year_of_era + era * 400 + (1 if month <= 2 else 0)
    return (year - 1 if year <= 0 else year, month, day)


def _is_bc(days: Int) -> Bool:
    return _from_days(days)[0] < 0


def _is_finite(microseconds: Int64) -> Bool:
    return microseconds != Int64.max and microseconds != Int64.min


def _check_range(microseconds: Int64) raises:
    if not Int64(_FIRST_DAY) * _DAY <= microseconds < Int64(_LAST_TIMESTAMP_DAY + 1) * _DAY:
        raise Error("the timestamp is out of range")


def _join(date: Date, time: Time) raises -> Int64:
    """Returns the microseconds since 2000-01-01 of a date and time."""
    if not date.is_finite():
        return Int64.max if date.days > 0 else Int64.min
    if Int(date.days) > _LAST_TIMESTAMP_DAY:
        raise Error("the timestamp is out of range")
    var microseconds = Int64(date.days) * _DAY + time.microseconds
    _check_range(microseconds)
    return microseconds


def _date_of(microseconds: Int64) -> Date:
    if not _is_finite(microseconds):
        return Date(days=Int32.max if microseconds > 0 else Int32.min)
    return Date(days=Int32(microseconds // _DAY))


def _time_of(microseconds: Int64) raises -> Time:
    if not _is_finite(microseconds):
        raise Error("an infinite timestamp has no time")
    return Time(microseconds=microseconds % _DAY)


def _write_date(mut writer: Some[Writer], days: Int):
    """Writes a date without the `BC`, which comes after the time."""
    var year, month, day = _from_days(days)
    _write_padded(writer, abs(year), 4)
    writer.write("-")
    _write_padded(writer, month, 2)
    writer.write("-")
    _write_padded(writer, day, 2)


def _write_timestamp(mut writer: Some[Writer], microseconds: Int64, offset: StaticString):
    if not _is_finite(microseconds):
        writer.write("infinity" if microseconds > 0 else "-infinity")
        return
    var days = Int(microseconds // _DAY)
    _write_date(writer, days)
    writer.write(" ")
    _write_time(writer, UInt64(microseconds % _DAY))
    writer.write(offset)
    if _is_bc(days):
        writer.write(" BC")


def _scan_date(mut scanner: _Scanner) -> Optional[Tuple[Int, Int, Int]]:
    """Reads a year, month and day."""
    guard case .some(year) = scanner.digits(4, 7) else:
        return None
    if not scanner.take("-"):
        return None
    guard case .some(month) = scanner.digits(2, 2) else:
        return None
    if not scanner.take("-"):
        return None
    guard case .some(day) = scanner.digits(2, 2) else:
        return None
    return (year, month, day)


def _scan_time(mut scanner: _Scanner) -> Optional[Tuple[Int, Int, Int, Int]]:
    """Reads an hour, minute, second and microsecond."""
    guard case .some(hour) = scanner.digits(2, 2) else:
        return None
    if not scanner.take(":"):
        return None
    guard case .some(minute) = scanner.digits(2, 2) else:
        return None
    if not scanner.take(":"):
        return None
    guard case .some(second) = scanner.digits(2, 2) else:
        return None
    guard case .some(microsecond) = scanner.fraction() else:
        return None
    return (hour, minute, second, microsecond)


def _scan_offset(mut scanner: _Scanner) -> Optional[Int64]:
    """Reads an offset from UTC, such as `Z`, `+02`, `+05:30` or `-04:56:02`, in microseconds."""
    if scanner.take("Z"):
        return Int64(0)
    var is_negative = scanner.take("-")
    if not is_negative and not scanner.take("+"):
        return None
    var seconds = 0
    var unit = 3600
    while True:
        guard case .some(value) = scanner.digits(2, 2) else:
            return None
        seconds += value * unit
        unit //= 60
        if unit == 0 or not scanner.take(":"):
            break
    return Int64(-seconds if is_negative else seconds) * 1_000_000


def _parse_timestamp(text: StringSpan) raises -> Tuple[Int64, Bool]:
    """Reads a date and time as microseconds since 2000-01-01, in UTC if there is an offset. Returns whether there is.
    """
    if text == "infinity":
        return (Int64.max, False)
    if text == "-infinity":
        return (Int64.min, False)
    var scanner = _Scanner(text)
    var date = _scan_date(scanner)
    var has_time = scanner.take(" ") or scanner.take("T")
    var time = _scan_time(scanner)
    var offset = _scan_offset(scanner)
    var is_bc = scanner.take(" BC")
    if not date or not has_time or not time or not scanner.at_end():
        raise Error(t"'{text}' is not a timestamp in ISO form")
    var year, month, day = date.value()
    var hour, minute, second, microsecond = time.value()
    # The date can be one day out of range before the offset is applied. More would overflow.
    var days = _checked_days(-year if is_bc else year, month, day)
    if not _FIRST_DAY - 1 <= days <= _LAST_TIMESTAMP_DAY + 1:
        raise Error("the timestamp is out of range")
    var microseconds = Int64(days) * _DAY + Time(hour, minute, second, microsecond).microseconds - offset.or_else(0)
    _check_range(microseconds)
    return (microseconds, Bool(offset))
