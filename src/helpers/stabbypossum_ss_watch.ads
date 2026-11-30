--  A task's secondary stack never gives back the room it took
--  (Stabbypossum_Page).  After each piece of work the task notes what it
--  did; when its high-water mark has passed a new threshold -- 512 KiB,
--  1, 2, 4 MiB and on, each power of two once per task -- one INFO line
--  says which task, how much, and what it was doing then.  Nothing
--  changes but the log: the lines show which pages and jobs to build on
--  the heap.
package Stabbypossum_SS_Watch is

   --  The first threshold, and the size from which a response is large.
   Threshold : constant := 512 * 1024;

   procedure Note (What : String);

   --  A response of Bytes for What: when it is Threshold or more, one INFO
   --  line each time, with the task's secondary-stack peak, so that how
   --  many large pages are served shows in the log.
   procedure Note_Response (What : String; Bytes : Natural);

end Stabbypossum_SS_Watch;
