with Ada.Finalization;
with System;

--  Minimal reusable SAX1 push-parser binding over libxml2 (xml_bridge.c).
--  A concrete feed-specific reader extends SAX_Handler and overrides the
--  seven element/text/DTD callbacks; the driving loop (reading chunks and
--  calling Feed) belongs to that caller, not to this package, since the
--  chunk source differs (a fixed in-memory document vs. an HTTP stream).
--
--  Security posture, unconditional and not configurable by a caller: no
--  entity resolution callback is ever installed in the underlying SAX
--  handler (xml_bridge.c), so external entities are never fetched or
--  substituted. Start_DTD additionally lets a caller reject any DOCTYPE
--  outright by calling Stop from within it, exactly like the prior
--  XMLAda-based reader's unconditional DTD rejection.
package Native_XML_SAX is
   type SAX_Handler is abstract tagged limited private;

   procedure Start_Element
     (Handler : in out SAX_Handler;
      Name    : String;
      Atts    : System.Address) is abstract;

   procedure End_Element
     (Handler : in out SAX_Handler;
      Name    : String) is abstract;

   procedure Characters
     (Handler : in out SAX_Handler;
      Ch      : String) is abstract;

   procedure Ignorable_Whitespace
     (Handler : in out SAX_Handler;
      Ch      : String) is abstract;

   procedure Comment
     (Handler : in out SAX_Handler;
      Ch      : String) is abstract;

   procedure Processing_Instruction
     (Handler : in out SAX_Handler;
      Target  : String;
      Data    : String) is abstract;

   --  Fires once per DOCTYPE, before any entity in it could be declared.
   --  Name/External_ID/System_ID are informational only; this package
   --  applies no policy of its own beyond never resolving entities, so a
   --  caller that must reject every DTD (as feed parsing does) calls Stop
   --  here itself.
   procedure Start_DTD
     (Handler     : in out SAX_Handler;
      Name        : String;
      External_ID : String;
      System_ID   : String) is abstract;

   --  Looks up one attribute from the raw (name, value) pair array a
   --  Start_Element call receives. Byte-exact match; "" if absent.
   function Attribute_Value
     (Atts : System.Address;
      Name : String) return String;

   --  Sum of every attribute name and value's byte length, for a caller's
   --  own bounded-input accounting.
   function Attributes_Total_Bytes (Atts : System.Address) return Natural;

   --  Allocates the underlying libxml2 push-parser context. False only on
   --  allocation failure (never called once already created for Handler).
   function Create (Handler : in out SAX_Handler'Class) return Boolean;

   --  Feeds one chunk (may be empty only when Last_Chunk); dispatches zero
   --  or more of the callbacks above synchronously before returning.
   --  Returns False once the underlying parser has reported a fatal
   --  libxml2-level error or Stop has been called; a caller must not feed
   --  further chunks after that. Last_Chunk must be True on the final
   --  call (with or without trailing bytes) so libxml2 finalizes parsing.
   function Feed
     (Handler     : in out SAX_Handler'Class;
      Data        : String;
      Last_Chunk  : Boolean) return Boolean;

   --  Halts parsing. Safe to call from inside any callback above (to stop
   --  after a caller-specific condition such as "first entry complete" or
   --  "input too large") or after the last Feed call returns.
   procedure Stop (Handler : in out SAX_Handler'Class);

   --  True only if libxml2 reached a well-formed end of document without
   --  reporting a warning, error or fatal error. Meaningless before the
   --  Last_Chunk call to Feed.
   function Well_Formed (Handler : SAX_Handler'Class) return Boolean;

private
   --  The libxml2 context is released when the handler goes out of scope,
   --  however its scope is left.
   type SAX_Handler is abstract new Ada.Finalization.Limited_Controlled
   with record
      Ctxt        : System.Address := System.Null_Address;
      Stopped     : Boolean := False;
      Had_Problem : Boolean := False;
   end record;

   overriding procedure Finalize (Handler : in out SAX_Handler);
end Native_XML_SAX;
