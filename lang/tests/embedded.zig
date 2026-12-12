//! Embed the conformance programs so compiler tests can compile them without
//! depending on the process working directory.

pub const hello = @embedFile("hello.ego");
pub const factorial = @embedFile("factorial.ego");
pub const structs = @embedFile("structs.ego");
pub const enums = @embedFile("enums.ego");
pub const arrays = @embedFile("arrays.ego");
