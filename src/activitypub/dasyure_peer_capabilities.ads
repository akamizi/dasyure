with Dasyure_Server_Config;
with Dasyure_Storage;

--  FEP-844e, read: what the server behind an address says it implements,
--  on its own Application, found where FEP-2677 (NodeInfo) and FEP-d556
--  (WebFinger) say it is.  The answer is kept a day with the objects,
--  under "capabilities:<origin>", so a delivery does not ask again.
package Dasyure_Peer_Capabilities is

   --  True when the server of URL declares RFC 9421 signatures and has
   --  not refused one since it was last asked.
   function Accepts_RFC9421
     (Config : Dasyure_Server_Config.Server_Config;
      Signer : Dasyure_Storage.User;
      URL    : String) return Boolean;

   --  A delivery signed that way was refused: until the next look, a
   --  day from the last one, the server gets the older signatures.
   procedure Refused_RFC9421
     (Config : Dasyure_Server_Config.Server_Config;
      URL    : String);

end Dasyure_Peer_Capabilities;
