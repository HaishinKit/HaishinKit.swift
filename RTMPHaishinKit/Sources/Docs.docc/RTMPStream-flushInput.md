# ``RTMPHaishinKit/RTMPStream/flushInput()``

Waits for earlier direct and mixer input to finish processing on the stream actor.

Stop submitting media and await this method before removing a preview or recorder that needs the last samples. The wait includes synchronous output callbacks. It does not wait for codec output, recorder writes, network delivery or buffer release.

Call it before starting ``RTMPStream/close()`` if you need a separate input barrier. Closing detaches and drains the current input queue. A concurrent flush can see a different queue.
