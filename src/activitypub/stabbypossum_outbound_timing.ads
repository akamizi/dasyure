--  Where the time of an outbound request goes, per task: resolving the
--  name and the HTTP exchange, summed over the requests the task makes
--  between Reset and the reading.  The delivery line reads them, so a
--  slow delivery says whether it waited on the name or on the server.

package Stabbypossum_Outbound_Timing is

   procedure Reset;
   procedure Add_Resolve (Spent : Duration);
   procedure Add_HTTP (Spent : Duration);

   function Resolve_MS return Natural;
   function HTTP_MS return Natural;
   function HTTP_Requests return Natural;

end Stabbypossum_Outbound_Timing;
