"""JSON-RPC 2.0 over stdio: one UTF-8 JSON message per line."""

from mintmancer_engine.rpc.messages import PROTOCOL_VERSION
from mintmancer_engine.rpc.server import serve

__all__ = ["PROTOCOL_VERSION", "serve"]
