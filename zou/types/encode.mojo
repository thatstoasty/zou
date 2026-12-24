"""How values are written for the server. Shared by parameters and COPY, so that both send the same thing."""
from zou.types.to_sql import ToSQLError
from zou.types.value_ref import ValueRef


def _append_value(value: ValueRef, mut out: List[Byte]) raises ToSQLError:
    """Appends a value in the text form Postgres reads. Bytes are appended as they are, and nothing for NULL.

    Args:
        value: The value.
        out: What to append to.

    Raises:
        ToSQLError.nul_byte: If a text contains a NUL byte.
    """
    match value:
        case .null():
            pass
        case .boolean(v):
            out.extend("true".as_bytes() if v else "false".as_bytes())
        case .integer(v):
            out.extend(String(v).as_bytes())
        case .real(v):
            out.extend(String(v).as_bytes())
        case .numeric(v):
            _append_text(v, out)
        case .text(v):
            _append_text(v, out)
        case .blob(v):
            out.extend(v)
        case .array(v):
            _append_text(v.text, out)


def _append_text(text: StringSpan, mut out: List[Byte]) raises ToSQLError:
    if Byte(0) in text.as_bytes():
        raise ToSQLError.nul_byte()
    out.extend(text.as_bytes())


def _append_hex(bytes: ImmSpan[Byte, _], mut out: List[Byte]):
    """Appends the hex digits of some bytes."""
    comptime DIGITS = "0123456789abcdef".as_bytes()
    for byte in bytes:
        out.append(DIGITS[Int(byte >> 4)])
        out.append(DIGITS[Int(byte & 15)])
