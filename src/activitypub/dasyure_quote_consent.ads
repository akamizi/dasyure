--  Consent to quotes between servers (FEP-044f, doc/quotes.md): asked for
--  the quotes written here, answered for those of our posts, checked for
--  those that arrive, and taken back.  The records are Dasyure_Quotes'.

with Dasyure_JSON;
with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Quote_Consent is

   subtype Server is Dasyure_Server_Config.Server_Config;

   --  Whoever wrote Object: attributedTo, an id or an object with one.
   function Author_Of (Object : Dasyure_JSON.Value) return String;

   --  The question to the quoted author: may Note, of ours, quote Target?
   function Msg_Request
     (Note : Dasyure_JSON.Value; Target, Target_Author : String)
     return Dasyure_JSON.Value;

   --  The answer to Request: yes with a Stamp, no without one.
   function Msg_Answer
     (Request         : Dasyure_JSON.Value;
      Quote_ID        : String;
      Owner           : String;
      Stamp           : String) return Dasyure_JSON.Value;

   --  Consent taken back: the Delete of Stamp.  It names no post.
   function Msg_Withdrawal
     (Stamp, Owner, Quote_Author : String) return Dasyure_JSON.Value;

   --  Note with that stamp, or with none for "".
   function With_Stamp
     (Note : Dasyure_JSON.Value; Stamp : String) return Dasyure_JSON.Value;

   --  The post a QuoteRequest is about: its instrument, else what our own
   --  request ids say.
   function Asked_Quote (Request : Dasyure_JSON.Value) return String;

   --  Document is a post of Actor's, on the actor's own host, that quotes
   --  Target.
   function Is_Quote_By
     (Document : Dasyure_JSON.Value; Actor, Target : String) return Boolean;

   --  The quotes that wait: asks for those written here, reads the stamps
   --  of the others, and once a day marks the stamps to be read again.
   --  Called by the maintenance loop.
   procedure Run (Config : Server);

   --  Reads the stamp of a quote that arrived, now.  A server that does not
   --  answer leaves it to Run.
   procedure Verify (Config : Server; Quote_ID : String);

   --  A QuoteRequest for a post of User's.  Notify is the stored quote when
   --  it was granted now, and "" otherwise.  False: to be tried again.
   function Answer_Request
     (Config  : Server;
      User    : Dasyure_Storage.User;
      Actor   : String;
      Request : Dasyure_JSON.Value;
      Notify  : out Dasyure_Storage.Text) return Boolean;

   --  The Accept or Reject of a question User asked.
   function Take_Answer
     (Config  : Server;
      User    : Dasyure_Storage.User;
      Actor   : String;
      Message : Dasyure_JSON.Value) return Boolean;

   --  User takes back the consent given to a quote of a post of theirs.
   --  Known is False when there is no such quote.
   function Withdraw
     (Config   : Server;
      User     : Dasyure_Storage.User;
      Quote_ID : String;
      Known    : out Boolean) return Boolean;

   --  The Delete of a stamp.  Signed is False when somebody else than Actor
   --  delivered it: then the stamp is only read again.
   function Take_Withdrawal
     (Config  : Server;
      Actor   : String;
      Signed  : Boolean;
      Message : Dasyure_JSON.Value) return Boolean;

end Dasyure_Quote_Consent;
