--  When a connection is too slow to keep, as Apache's mod_reqtimeout
--  judges it.  Each HTTP worker serves one connection at a time, so a
--  client that trickles its bytes holds a worker; sixteen such clients
--  held them all.
--
--  The bridge to libmicrohttpd says what the connection is waiting for and
--  for how long; this decides.  Answering is never judged here: a reader
--  too slow to take the answer is the library's idle timeout's.
package Stabbypossum_Slow_Client_Helpers
  with SPARK_Mode
is
   pragma Pure;

   --  The first request on a new connection must begin within a second;
   --  traefik's pooled connections may wait longer between two.
   First_Request_MS : constant := 1_000;
   Next_Request_MS  : constant := 5_000;
   --  The header block, from its request line.
   Headers_MS       : constant := 5_000;
   --  A body begins within two seconds of its headers, and then each
   --  500 bytes buys one more second.
   Body_Start_MS    : constant := 2_000;
   Body_Rate        : constant := 500;

   --  A connection lives far less than 2**40 ms (some 35 years) and its
   --  body is far smaller than 2**40 bytes: bounds the products below.
   subtype Milliseconds is Long_Long_Integer range 0 .. 2 ** 40;
   subtype Byte_Count is Long_Long_Integer range 0 .. 2 ** 40;

   --  The same order as enum phase in mhd_bridge.c.
   type Phase is
     (No_Connection, First_Request, Next_Request, Reading_Headers,
      Awaiting_Body, Reading_Body, Answering);

   --  The same order as the reason codes mhd_bridge.c is handed.
   type Verdict is
     (Keep, Request_Late, Idle_Too_Long, Headers_Late, Body_Late,
      Body_Too_Slow);

   --  Elapsed: since the phase began; Awaiting_Body and Reading_Body
   --  share one beginning, the end of the headers.
   function Judge
     (Current  : Phase;
      Elapsed  : Milliseconds;
      Received : Byte_Count) return Verdict
     with
       Global => null,
       Post   =>
         Judge'Result =
           (case Current is
              when No_Connection | Answering => Keep,
              when First_Request =>
                (if Elapsed > First_Request_MS then Request_Late else Keep),
              when Next_Request =>
                (if Elapsed > Next_Request_MS then Idle_Too_Long else Keep),
              when Reading_Headers =>
                (if Elapsed > Headers_MS then Headers_Late else Keep),
              when Awaiting_Body =>
                (if Elapsed > Body_Start_MS then Body_Late else Keep),
              when Reading_Body =>
                (if Elapsed * Body_Rate
                    > Body_Start_MS * Body_Rate + Received * 1_000
                 then Body_Too_Slow else Keep));
end Stabbypossum_Slow_Client_Helpers;
