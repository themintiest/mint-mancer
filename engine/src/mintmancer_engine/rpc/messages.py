"""The shapes of JSON-RPC messages: the protocol version, error codes and error responses."""

# Must equal `x-protocol-version` in protocol/protocol.schema.json.
PROTOCOL_VERSION = 1

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
# A Job failed; `data` holds the reason as a protocol error code.
JOB_FAILED = -32000

type Json = dict[str, object]


class RpcError(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def error_response(request_id: object, code: int, message: str) -> Json:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}
