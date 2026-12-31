# ``SRTHaishinKit/SRTStream/flushInput()``

Waits for earlier direct and mixer input to finish processing on the stream actor.

Stop submitting media and await this method before removing an output or calling ``SRTStream/close()`` if you need the last preview samples. Closing can discard pending input and release waiters.

The wait includes synchronous output callbacks. Encoding, recorder writes, transport stream delivery and buffer retention can continue after it returns.
