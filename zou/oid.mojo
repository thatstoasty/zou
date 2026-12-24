"""OIDs of the built-in types whose values zou decodes (from `pg_type.dat`)."""
from zou.libpq.types import Oid


comptime BOOL_OID: Oid = 16
"""`boolean`."""
comptime BYTEA_OID: Oid = 17
"""`bytea`."""
comptime INT8_OID: Oid = 20
"""`bigint`."""
comptime INT2_OID: Oid = 21
"""`smallint`."""
comptime INT4_OID: Oid = 23
"""`integer`."""
comptime TEXT_OID: Oid = 25
"""`text`."""
comptime OID_OID: Oid = 26
"""`oid`."""
comptime FLOAT4_OID: Oid = 700
"""`real`."""
comptime FLOAT8_OID: Oid = 701
"""`double precision`."""
comptime NUMERIC_OID: Oid = 1700
"""`numeric`."""
