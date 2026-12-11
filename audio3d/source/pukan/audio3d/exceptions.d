module pukan.audio3d.exceptions;

import pukan.exceptions: PukanException;

/// Base of every exception thrown by pukan.audio3d.
class AudioException : PukanException
{
    this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable nextInChain = null) pure @safe
    {
        super(msg, file, line, nextInChain);
    }
}

/// An OpenAL or EFX call failed. `code` is the AL/ALC error value.
class OpenAlException : AudioException
{
    immutable int code;

    this(int code, string msg, string file = __FILE__, size_t line = __LINE__, Throwable nextInChain = null) pure @safe
    {
        super(msg, file, line, nextInChain);
        this.code = code;
    }
}

/// A sound file could not be opened or decoded.
class AudioDecodeException : AudioException
{
    this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable nextInChain = null) pure @safe
    {
        super(msg, file, line, nextInChain);
    }
}

unittest
{
    import pukan.exceptions: PukanException;
    bool caught;
    try
        throw new AudioException("audio failure");
    catch(PukanException)
        caught = true;
    assert(caught);

    const error = new OpenAlException(0xA004, "invalid operation");
    assert(error.code == 0xA004);
    assert(cast(PukanException) error !is null);
}
