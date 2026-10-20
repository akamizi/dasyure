package Native_JSON is
   type Result is
     (OK, Invalid_JSON, Memory_Limit, Output_Limit, Wrong_Root,
      Internal_Error, Input_Limit, Depth_Limit);
   subtype Allocation_Budget is Positive range 1 .. 8_388_608;
   --  Prototype: one owned parse/serialize transaction. No C values escape.
   --  Last is a byte COUNT, independent of Output's lower bound.
   procedure Normalize
     (Input : String; Output : out String; Last : out Natural;
      Status : out Result; Budget : Allocation_Budget := 8_388_608)
     with Post => Last <= Output'Length
       and then (if Status /= OK then Last = 0);
end Native_JSON;
