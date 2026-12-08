extends RefCounted  # cov:-
## Oracle fixture for test_oracle_fixtures.gd. EVERY code line carries a marker
## stating what GUTCheck must report after one call to run():
##   cov:N    the line has a DA record with exactly N hits
##   cov:-    the line has NO DA record (not executable: declarations, defs)
##   br:a/b   branch hits recorded on this line, in (block, branch) order
##   fn:N     the function defined on this line reports N calls (FNDA)
## A code line without a cov: marker fails the test, so this file is a
## complete specification. Values are derived by reading run(), not by
## running GUTCheck.

signal changed(value: int)  # cov:-
enum Mode { A, B }  # cov:-
const LIMIT := 3  # cov:-
const TABLE := {"a": 1}  # cov:-
@warning_ignore("unused_private_class_variable")  # cov:-
var _annotated := 1  # cov:-
var member := 10  # cov:-
var computed := LIMIT * 2  # cov:-
static var counter := 0  # cov:-
var prop: int:  # cov:-
	get:  # cov:-
		return member + 1  # cov:2
	set(value):  # cov:-
		member = value  # cov:1


func run() -> Array:  # fn:1 cov:-
	var out: Array = []  # cov:1
	out.append(prop)  # cov:1
	prop = 5  # cov:1
	out.append(prop)  # cov:1
	for i in range(3):  # cov:1 br:1/0
		out.append(_twice(i))  # cov:3
	var n := 0  # cov:1
	while n < 2:  # cov:3 br:2/1
		n += 1  # cov:2
	match n:  # cov:1
		1:  # cov:0 br:0
			out.append("one")  # cov:0
		2:  # cov:1 br:1
			out.append("two")  # cov:1
	if n > 5:  # cov:1 br:0/1
		out.append("big")  # cov:0
	elif n == 2:  # cov:1 br:1/0
		out.append("two again")  # cov:1
	else:  # cov:0 br:0
		out.append("other")  # cov:0
	out.append("yes" if n == 2 else "no")  # cov:1 br:1/0
	var a := 1; var b := 2  # cov:1
	out.append(a + b)  # cov:1
	var f := func(x: int) -> int:  # cov:1
		return x * 3  # cov:2
	out.append(f.call(1))  # cov:1
	out.append(f.call(2))  # cov:1
	out.append(Inner.new().value())  # cov:1
	return out  # cov:1


func _twice(x: int) -> int:  # fn:3 cov:-
	return x * 2  # cov:3


func _never() -> void:  # fn:0 cov:-
	print("unreachable")  # cov:0


class Inner:  # cov:-
	var v := 7  # cov:-

	func value() -> int:  # fn:1 cov:-
		return v  # cov:1
