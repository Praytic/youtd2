extends RefCounted
## A local-only transport. Tests control when a request completes.

const MAX_DELIVERED := 32

var delivered: Array[Dictionary] = []
var _jobs: Dictionary = {}


func submit(category: String, complete: Callable) -> void:
	_jobs[category] = complete


func cancel(category: String) -> void:
	_jobs.erase(category)


func pending_callback(category: String) -> Callable:
	return _jobs.get(category, Callable())


func complete(category: String) -> void:
	var callback := pending_callback(category)
	_jobs.erase(category)
	if callback.is_valid():
		callback.call()


func record(category: String, payload: Dictionary) -> void:
	if delivered.size() == MAX_DELIVERED:
		delivered.pop_front()
	delivered.append({"category": category, "payload": payload.duplicate(true)})
