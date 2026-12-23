with Ada.Strings.Unbounded;

with Dasyure_JSON;
with Dasyure_Quote_Helpers;
with Dasyure_Server_Config;

--  Consent to quotes (FEP-044f), as it is kept: one small file for each
--  post that quotes somebody else's, under quotes/, named by the md5 of
--  its id.  It says which post it quotes, whether that post's author
--  agreed, and the stamp that proves it: one of ours when the quoted post
--  was written here, the other server's otherwise.
--
--    quotes/<md5 of the quoting post>.json   the record
--    quotes/stamps/<md5 of the stamp>        the quoting post's id
--    quotes/todo/<md5 of the quoting post>   a stamp to read, or a
--                                            request to send
--
--  Nothing here uses the network: Dasyure_Quote_Consent does.
package Dasyure_Quotes is
   use Ada.Strings.Unbounded;
   use Dasyure_Quote_Helpers;

   type Quote_Record is record
      Quote   : Unbounded_String;  --  the post that quotes
      Target  : Unbounded_String;  --  the quoted post
      Author  : Unbounded_String;  --  the quoted post's author
      Stamp   : Unbounded_String;  --  "" while there is none
      State   : Quote_State := Pending;
      Checked : Long_Long_Integer := 0;  --  Unix time; 0, never
   end record;

   function Find
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String;
      Item     : out Quote_Record) return Boolean;

   function Find_By_Stamp
     (Config : Dasyure_Server_Config.Server_Config;
      Stamp  : String;
      Item   : out Quote_Record) return Boolean;

   --  The stamp Author gave under <author>/q/<Key>, while it stands.
   function Find_Given
     (Config : Dasyure_Server_Config.Server_Config;
      Author : String;
      Key    : String;
      Item   : out Quote_Record) return Boolean;

   function Save
     (Config : Dasyure_Server_Config.Server_Config;
      Item   : Quote_Record) return Boolean;

   --  The quoting post is gone: its record, its stamp's and what was
   --  still to do for it.
   procedure Forget
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String);

   --  Quote_ID by Author was found quoting Target, with Stamp as the
   --  consent it claims, "" for none.  Unless both are by the same author
   --  the quote now waits for consent: a stamp of theirs is to be read, a
   --  quote of ours to be asked for (For_Each_Due).  A stamp of ours is
   --  believed only from the record.
   procedure Expect
     (Config        : Dasyure_Server_Config.Server_Config;
      Quote_ID      : String;
      Target        : String;
      Author        : String;
      Target_Author : String;
      Stamp         : String);

   --  Accepted for one's own post; for anyone else's what the record
   --  says of this very target, and Pending when there is none.
   function Current_State
     (Config        : Dasyure_Server_Config.Server_Config;
      Quote_ID      : String;
      Target        : String;
      Author        : String;
      Target_Author : String) return Quote_State;

   --  Work left for the queue loop, not before the Unix time Due.
   function Put_Off
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String;
      Due      : Long_Long_Integer) return Boolean;
   procedure Done
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String);
   --  Process gets at most Limit quoting posts whose time has come.
   procedure For_Each_Due
     (Config  : Dasyure_Server_Config.Server_Config;
      Limit   : Positive;
      Process : not null access procedure (Quote_ID : String));
   --  Every record.
   procedure For_Each
     (Config  : Dasyure_Server_Config.Server_Config;
      Process : not null access procedure (Item : Quote_Record));

   --  Whether URL is on this server.
   function Is_Local
     (Config : Dasyure_Server_Config.Server_Config;
      URL    : String) return Boolean;

   function Unix_Now return Long_Long_Integer;

   --  The post an object quotes, under the first name the software that
   --  wrote it uses: FEP-044f (Mastodon), Fedibird, Misskey.
   function Quoted_ID (Object : Dasyure_JSON.Value) return String;

   function Stamp_ID (Author, Quote_ID : String) return String;
   function Stamp_JSON (Item : Quote_Record) return Dasyure_JSON.Value;
   --  Document, read at ID, is Author's consent to Quote_ID quoting
   --  Target.
   function Is_Stamp_Of
     (Document : Dasyure_JSON.Value;
      ID       : String;
      Quote_ID : String;
      Target   : String;
      Author   : String) return Boolean;

   --  A note's "interactionPolicy".
   function Interaction_Policy
     (Actor : String; Policy : Quote_Policy) return Dasyure_JSON.Value;

   --  The "@context" with the terms of quotes, policies and stamps.
   function Context return Dasyure_JSON.Value;

end Dasyure_Quotes;
