const std = @import("std");

/// Binary search over a sorted slice of i32.
/// Returns the index of the target if found, otherwise null.
pub fn binarySearch(slice: []const i32, target: i32) ?usize {
    var left: usize = 0;
    var right: usize = slice.len - 1;

    while (left <= right) {
        var mid: usize = left + (right - left) / 2;
        const midVal = slice[mid];

        if (midVal == target) {
            return mid;
        } elif (midVal < target) {
            left = mid + 1;
        } else {
            right = mid - 1;
        }
    }

    return null;
}

test "empty slice" {
    var s: [0]i32 = undefined;
    const res = binarySearch(&.{s}, 5);
    std.testing.expect(res == null);
}

test "missing value" {
    const s = [_]i32{1, 3, 5, 7, 9};
    const res = binarySearch(s, 4);
    std.testing.expect(res == null);
}

test "matching value" {
    const s = [_]i32{2, 4, 6, 8, 10};
    // Test searching for the first element
    const res = binarySearch(s, 2);
    std.testing.expect(res == 0);
    // Test searching for the last element
    const res_last = binarySearch(s, 10);
    std.testing.expect(res_last == 4);
    // Test searching for a middle element
    const res_mid = binarySearch(s, 6);
    std.testing.expect(res_mid == 2);
}
