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
comptime NAME_OID: Oid = 19
"""`name`."""
comptime JSON_OID: Oid = 114
"""`json`."""
comptime BPCHAR_OID: Oid = 1042
"""`char(n)`."""
comptime VARCHAR_OID: Oid = 1043
"""`varchar`."""
comptime FLOAT4_OID: Oid = 700
"""`real`."""
comptime FLOAT8_OID: Oid = 701
"""`double precision`."""
comptime NUMERIC_OID: Oid = 1700
"""`numeric`."""
comptime BOOL_ARRAY_OID: Oid = 1000
"""`boolean[]`."""
comptime BYTEA_ARRAY_OID: Oid = 1001
"""`bytea[]`."""
comptime CHAR_ARRAY_OID: Oid = 1002
"""`"char"[]`."""
comptime NAME_ARRAY_OID: Oid = 1003
"""`name[]`."""
comptime INT2_ARRAY_OID: Oid = 1005
"""`smallint[]`."""
comptime INT4_ARRAY_OID: Oid = 1007
"""`integer[]`."""
comptime TEXT_ARRAY_OID: Oid = 1009
"""`text[]`."""
comptime BPCHAR_ARRAY_OID: Oid = 1014
"""`char(n)[]`."""
comptime VARCHAR_ARRAY_OID: Oid = 1015
"""`varchar[]`."""
comptime INT8_ARRAY_OID: Oid = 1016
"""`bigint[]`."""
comptime FLOAT4_ARRAY_OID: Oid = 1021
"""`real[]`."""
comptime FLOAT8_ARRAY_OID: Oid = 1022
"""`double precision[]`."""
comptime OID_ARRAY_OID: Oid = 1028
"""`oid[]`."""
comptime INET_ARRAY_OID: Oid = 1041
"""`inet[]`."""
comptime CIDR_ARRAY_OID: Oid = 651
"""`cidr[]`."""
comptime XML_ARRAY_OID: Oid = 143
"""`xml[]`."""
comptime JSON_ARRAY_OID: Oid = 199
"""`json[]`."""
comptime TIMESTAMP_ARRAY_OID: Oid = 1115
"""`timestamp[]`."""
comptime DATE_ARRAY_OID: Oid = 1182
"""`date[]`."""
comptime TIME_ARRAY_OID: Oid = 1183
"""`time[]`."""
comptime TIMESTAMPTZ_ARRAY_OID: Oid = 1185
"""`timestamptz[]`."""
comptime INTERVAL_ARRAY_OID: Oid = 1187
"""`interval[]`."""
comptime NUMERIC_ARRAY_OID: Oid = 1231
"""`numeric[]`."""
comptime TIMETZ_ARRAY_OID: Oid = 1270
"""`timetz[]`."""
comptime UUID_ARRAY_OID: Oid = 2951
"""`uuid[]`."""
comptime JSONB_ARRAY_OID: Oid = 3807
"""`jsonb[]`."""
