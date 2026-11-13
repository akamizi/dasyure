with Stabbypossum_Server_Config;

--  Whether a remote instance speaks ActivityPub as it should, judged from
--  what it answers to the requests a well-formed server must answer: an
--  actor's document, an object it pointed us to, a delivery.  A domain
--  that changed hands, a server turned into a blog, one still in
--  development: the 443 answers, the protocol does not, or only now and
--  then.
--
--  Each outcome is noted in memory; every minute Run adds them to the
--  domain's own file, protocol-health/<md5 of the host>.json, which keeps
--  them by day for a week, and judges it
--  (Stabbypossum_Protocol_Health_Helpers.Classify).  A domain that never
--  answers well gets a "Not ActivityPub" row on the instance's table, one
--  that answers badly more than once in ten a "Malformed ActivityPub" one.
--  The row is written as the administrator would write it, with origin
--  protocol-check: it stays until somebody removes it, so an instance
--  that grows up can be let back in.  A domain that already has a row is
--  never touched.
package Stabbypossum_Protocol_Health is

   --  A fetch of an actor or of an object the remote pointed us to:
   --  Garbage when a 2xx brought something that is not ActivityPub.
   procedure Note_Fetch (URL : String; Status : Integer; Garbage : Boolean);

   --  A delivery to an inbox, by the status it got.
   procedure Note_Delivery (Inbox : String; Status : Integer);

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Protocol_Health;
