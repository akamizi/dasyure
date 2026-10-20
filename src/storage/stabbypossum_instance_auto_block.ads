with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_Sweep_Schedule;

package Stabbypossum_Instance_Auto_Block is
   --  Returns 1 when the durable probe job should be published, 0 when no
   --  probe is due, and a negative value on a local storage error.
   function Record_Delivery_Result
     (Base        : String;
      Remote_Host : String;
      Successful  : Boolean) return Integer;

   function Apply_Probe_Report
     (Base        : String;
      Remote_Host : String;
      Software    : String;
      Report      : Stabbypossum_Instance_Policy_Helpers.Probe_Report)
      return Integer;

   function Handle_Signed_Activity
     (Base        : String;
      Actor_URL   : String;
      Remote_Host : String) return Integer;

   function Pass_Opaque
     (Base        : String;
      Remote_Host : String) return Integer;

   function Block
     (Base     : String;
      Instance : String;
      Host     : String) return Integer;

   function Unblock
     (Base : String;
      Host : String) return Integer;

   function Set_Nuked
     (Base       : String;
      Instance   : String;
      Host       : String;
      Local_Host : String;
      Nuked      : Boolean) return Integer;

   function Is_Blocked
     (Base : String;
      Host : String) return Boolean;

   function Is_Manually_Blocked
     (Base : String;
      Host : String) return Boolean;

   function Is_Automatically_Blocked
     (Base : String;
      Host : String) return Boolean;

   function Is_Opaque
     (Base : String;
      Host : String) return Boolean;

   --  The two automatic states, each of which is a claim about somebody
   --  else's server and so can quietly stop being true.
   type Automatic_State is (Blocked_Automatically, Opaque_Instance);

   --  Calls Visit with the hostname of every instance held in that
   --  state, up to Limit of them, and reports how many it reached.
   --
   --  Bounded on purpose: every host a sweep hands on costs three
   --  requests to a server that has already refused us once, so a long
   --  list is worked through over several runs rather than in one
   --  burst that would look like abuse from the other side.
   procedure Map_Hosts_In_State
     (Base    : String;
      State   : Automatic_State;
      Limit   : Natural;
      Visited : out Natural;
      Visit   : not null access procedure (Host : String));

   --  Seconds since that sweep last ran, and the largest the schedule
   --  can hold when nothing says it ever did -- a server that has never
   --  swept sweeps at once.
   --
   --  Typed as the schedule's own range rather than Natural: passing a
   --  plain Natural'Last to Is_Due is a range error, and the one place
   --  that would have raised it is the worker loop, on the first start
   --  of every server.
   --
   --  Kept on disk rather than counted from process start: the interval
   --  is a day and a deploy can come every few minutes, so a schedule
   --  that restarted with the process would never reach its first
   --  sweep on a server being worked on.
   function Seconds_Since_Sweep
     (Base  : String;
      State : Automatic_State)
      return Stabbypossum_Sweep_Schedule.Clock_Seconds;

   --  Written after a sweep has been handed its hosts, so a crash
   --  halfway through costs at most one interval rather than the
   --  schedule.
   procedure Note_Sweep
     (Base  : String;
      State : Automatic_State);

   function Is_Administratively_Passed
     (Base : String;
      Host : String) return Boolean;
end Stabbypossum_Instance_Auto_Block;
