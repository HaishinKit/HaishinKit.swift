# ``RTCHaishinKit/RTCStream/flushInput()``

Waits for earlier direct and mixer input to finish processing on the stream actor.

Stop submitting media and await this method before removing an output or changing direction if you need the last preview samples. Starting or stopping sending can replace the queue, discard pending input and release waiters.

The wait includes synchronous output callbacks. Encoding, recorder writes, peer delivery and buffer retention can continue after it returns.
