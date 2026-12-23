package body Dasyure_Quote_Helpers
  with SPARK_Mode
is
   function Policy_Of (Name : String) return Quote_Policy is
   begin
      if Name = "followers" then
         return Followers_Only;
      elsif Name = "nobody" then
         return Nobody;
      else
         return Everyone;
      end if;
   end Policy_Of;

   function May_Quote
     (Policy      : Quote_Policy;
      Open        : Boolean;
      Same_Author : Boolean;
      Follower    : Boolean;
      Refused     : Boolean) return Boolean
   is
   begin
      if Same_Author then
         return True;
      elsif not Open or else Refused then
         return False;
      end if;
      case Policy is
         when Everyone       => return True;
         when Followers_Only => return Follower;
         when Nobody         => return False;
      end case;
   end May_Quote;

   function Valid_Stamp
     (Is_Authorization : Boolean;
      Same_Host        : Boolean;
      Quote_Matches    : Boolean;
      Target_Matches   : Boolean;
      Author_Matches   : Boolean) return Boolean
   is
   begin
      return Is_Authorization
        and then Same_Host
        and then Quote_Matches
        and then Target_Matches
        and then Author_Matches;
   end Valid_Stamp;

   function After
     (State : Quote_State; Answer : Quote_Answer) return Quote_State
   is
   begin
      case State is
         when Rejected | Revoked =>
            return State;
         when Pending | Accepted =>
            case Answer is
               when Granted   => return Accepted;
               when Denied    => return Rejected;
               when Withdrawn => return Revoked;
            end case;
      end case;
   end After;
end Dasyure_Quote_Helpers;
