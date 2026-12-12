//! Standard-library sources embedded for the compiler's default std root.

pub const core = @embedFile("core.ego");
pub const io = @embedFile("io.ego");
pub const mem = @embedFile("mem.ego");
pub const string = @embedFile("string.ego");
