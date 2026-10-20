--  Composing a From header, which is easy to get wrong and was.
--
--  A From header is a display name followed by an address in angle
--  brackets.  The address part is mechanical; the name is not.  RFC
--  5322 lets a name stand bare only if it is made of atoms -- letters,
--  digits and a short list of marks.  Put a comma in it and a reader
--  sees two addresses; put a full stop, a colon or a quote in it and
--  the header is malformed.  That is not theory: a relay refused every
--  message from the blog for exactly this, and the symptom was silence
--  rather than an error.
--
--  So the name is quoted whenever it is not plainly safe, and the
--  address is assembled from the two fields an administrator fills in:
--  a mailbox, and a domain.  Either may already carry the other -- a
--  mailbox written in full is taken as it is -- because somebody
--  filling a form should not have to know which half we wanted.
package Stabbypossum_Mail_From_Helpers
  with SPARK_Mode
is
   pragma Pure;

   --  A display name that needs no quoting: RFC 5322 atext plus the
   --  spaces between words.  Anything else, including the empty name,
   --  is handled by the caller below.
   function Is_Bare_Safe (Name : String) return Boolean
     with Global => null;

   --  The display name as it may appear in a header: bare when it is
   --  plainly safe, and otherwise wrapped in quotes with the two
   --  characters that end a quoted string escaped.  An empty name
   --  returns empty, and the caller writes only the address.
   function Quoted_Display (Name : String) return String
     with
       Global => null,
       Post => Quoted_Display'Result'Length <= 2 * Name'Length + 2;

   --  The longest header this builds, so the caller can size a buffer
   --  without guessing: two quotes and a backslash before every
   --  character of the name, the brackets, and the address.
   function Header_Length_Bound
     (Name : String; Mailbox : String; Domain : String) return Natural
     with
       Global => null,
       Post => Header_Length_Bound'Result >=
         Name'Length + Mailbox'Length + Domain'Length;

end Stabbypossum_Mail_From_Helpers;
